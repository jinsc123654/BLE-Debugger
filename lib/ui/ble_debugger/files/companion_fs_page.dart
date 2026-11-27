import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/companion_fs_client.dart';
import 'package:sifli_companion/ble/companion_fs_proto.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/log/app_log.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// 设备文件页（BLE MTP / Companion FS）。
///
/// 服务 0xFF10：0xFF15 命令、0xFF16 数据（Notify）。支持列目录、进入/返回、
/// 下载（READ 分片 → App 文档目录）、上传（WRITE_OPEN/DATA/CLOSE + `.part`
/// 续传）、删除、新建目录、重命名；错误显示设备返回的正 errno。
///
/// 路由参数：`BluetoothDevice`，或 `{'device': BluetoothDevice}`；为空时
/// 自动使用 [BleManager] 里第一台已连接设备，并随连接变化切换。
class CompanionFsPage extends StatefulWidget {
  /// 创建设备文件页。
  const CompanionFsPage({super.key, this.asTab = false});

  /// 是否作为底部 Tab 页（由 [BleDebuggerShell] 持有）。
  ///
  /// Tab 页在 App 启动时就已挂载，但此时不应主动发现/配对设备（会打扰
  /// 「设备」页的连接流程）；由 [CompanionFsPageState.onTabShown] 在切到本页
  /// 时才拉起文件会话。独立路由页（`Get.toNamed`）则立即初始化。
  final bool asTab;

  @override
  State<CompanionFsPage> createState() => CompanionFsPageState();
}

/// [CompanionFsPage] 的状态：连接绑定、路径导航与文件操作。
class CompanionFsPageState extends State<CompanionFsPage> {
  /// 当前目标设备（断连后保留，便于「重新连接」）。
  BluetoothDevice? _device;

  /// 共享 FS 客户端（同一设备多页面共用，内部串行）。
  CompanionFsClient? _client;

  /// 连接状态订阅。
  StreamSubscription<BluetoothConnectionState>? _connSub;

  /// 当前已连接设备（用于设备切换）。
  List<BluetoothDevice> _connected = const [];

  /// 当前目录（线上相对路径，根为空串）。
  String _dir = '';

  /// 当前目录条目。
  List<CompanionFsEntry> _entries = const [];

  /// 是否正在列目录 / 执行操作。
  bool _busy = false;

  /// 错误信息（含正 errno）。
  String? _error;

  /// 状态信息（传输进度 / 操作结果）。
  String? _status;

  /// 传输进度字节。
  int _xferDone = 0;

  /// 传输总字节。
  int _xferTotal = 0;

  /// 设备配对状态（Android）。
  BluetoothBondState? _bondState;

  /// 本次进入页面是否已弹过配对提示。
  bool _pairPrompted = false;

  /// 是否正在配对。
  bool _pairing = false;

  /// 协商后的 MTU（展示用）。
  int _mtu = 0;

  /// 是否已被激活（Tab 页切到本页 / 路由页首次构建）。
  bool _activated = false;

  /// 周期读取开关。
  bool _periodicOn = false;

  /// 周期读取本轮是否执行中（防重入）。
  bool _periodicRunning = false;

  /// 周期读取定时器。
  Timer? _periodicTimer;

  /// 周期读取成功计数。
  int _periodicOk = 0;

  /// 周期读取失败计数。
  int _periodicFail = 0;

  /// 周期读取跳过计数（手动传输/页面忙）。
  int _periodicSkip = 0;

  /// 周期读取成功轮数。
  int _periodicRounds = 0;

  /// 最近一轮耗时（ms）。
  int? _periodicLastMs;

  /// 最近一轮结果文案。
  String? _periodicLastResult;

  /// 最近一轮 STAT 到的文件大小。
  int? _periodicLastSize;

  /// 最近一轮短读续读次数。
  int _periodicLastRetries = 0;

  /// 上一轮成功读取的 CRC32（用于「连续两轮一致」附加显示）。
  int? _periodicLastCrc;

  /// 周期读取间隔。
  static const int _periodicIntervalSec = 60;

  /// 周期读取目标文件。
  static const String _runFilePath = '/settings/run';

  /// 当前已挂状态监听的客户端。
  CompanionFsClient? _statusClient;

  /// 上次是否为断开态（用于自动重连后静默恢复目录）。
  bool _disconnected = false;

  /// Tab 页当前是否可见（由壳在切换 Tab 时维护）。
  bool _visible = false;

  /// 失败后可重试的操作（错误卡片上的「重试」按钮）。
  Future<void> Function()? _retryOp;

  /// 当前操作代号：看门狗中止 / 新操作开始后，迟到回调据此丢弃。
  int _opId = 0;

  /// 最近一次传输进度时间（无进度看门狗用）。
  DateTime _lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 单次传输无进度看门狗。
  Timer? _stallWatchdog;

  /// 传输多久没有进度就判定卡死（链路掉线但 write 未返回）。
  static const Duration _stallTimeout = Duration(seconds: 30);

  /// 日志 tag。
  static const String _tag = 'CompanionFsPage';

  @override
  void initState() {
    super.initState();
    _connected = BleManager().connectedDevices;
    BleManager().connectionsListenable.addListener(_onConnectionsChanged);
    if (!widget.asTab) {
      _activated = true;
      _visible = true;
      _bindInitialDevice(Get.arguments);
    }
  }

  /// Tab 页被切到时由壳调用：懒加载文件会话，避免启动即发现/配对。
  void onTabShown() {
    if (!mounted) return;
    _visible = true;
    if (_activated) {
      setState(() => _connected = BleManager().connectedDevices);
      // 回到本页时刷新一次目录（传输中不打扰）。
      if (_isConnected && !_busy) unawaited(_refresh());
      return;
    }
    _activated = true;
    _connected = BleManager().connectedDevices;
    if (_device == null && _connected.isNotEmpty) {
      _bind(_connected.first);
    } else {
      setState(() {});
    }
  }

  /// Tab 页被切走时由壳调用。
  void onTabHidden() {
    _visible = false;
  }

  /// 解析路由参数并绑定设备（独立路由页）。
  void _bindInitialDevice(Object? arg) {
    BluetoothDevice? initial;
    if (arg is BluetoothDevice) {
      initial = arg;
    } else if (arg is Map) {
      final device = arg['device'];
      if (device is BluetoothDevice) initial = device;
    }
    initial ??= _connected.isEmpty ? null : _connected.first;
    if (initial != null) {
      _bind(initial);
    }
  }

  @override
  void dispose() {
    // 页面卸载：让在途回调失效、停掉看门狗/周期任务，再释放共享客户端。
    _opId++;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _periodicOn = false;
    _stallWatchdog?.cancel();
    _stallWatchdog = null;
    _retryOp = null;
    BleManager().connectionsListenable.removeListener(_onConnectionsChanged);
    _connSub?.cancel();
    _connSub = null;
    _bindStatusListener(null);
    final client = _client;
    _client = null;
    if (client != null) CompanionFsClient.release(client);
    super.dispose();
  }

  /// 把状态快照监听挂到当前客户端（客户端被看门狗替换时重新挂）。
  void _bindStatusListener(CompanionFsClient? client) {
    if (identical(client, _statusClient)) return;
    _statusClient?.statusListenable.removeListener(_onStatusTick);
    _statusClient = client;
    client?.statusListenable.addListener(_onStatusTick);
  }

  /// 0xFF12 快照变化时刷新卡片。
  void _onStatusTick() {
    if (!mounted) return;
    setState(() {});
  }

  /// 已连接设备列表变化：激活后自动绑定第一台 / 标记断开。
  void _onConnectionsChanged() {
    if (!mounted) return;
    final list = BleManager().connectionsListenable.value;
    setState(() => _connected = list);
    final device = _device;
    if (device == null) {
      if (_activated && _visible && list.isNotEmpty) _bind(list.first);
      return;
    }
    final stillConnected = list.any(
      (d) => d.remoteId.str == device.remoteId.str,
    );
    if (stillConnected) {
      // 自动重连成功：静默恢复目录（仅当上次是断开态且没有正在进行的操作）。
      final client = _client;
      if (_disconnected &&
          client != null &&
          !_busy &&
          _entries.isEmpty &&
          !client.isReady) {
        unawaited(_refresh());
      }
      return;
    }
    _disconnected = true;
    unawaited(_client?.reset());
    setState(() {
      _entries = const [];
      _busy = false;
      _status = LocaleKeys.dbgFsDisconnected.tr;
      _xferDone = 0;
      _xferTotal = 0;
    });
  }

  /// 绑定/切换设备：释放旧客户端并拉起新会话。
  void _bind(BluetoothDevice device) {
    if (_device?.remoteId.str == device.remoteId.str && _client != null) {
      return;
    }
    _opId++;
    _stallWatchdog?.cancel();
    _stallWatchdog = null;
    _retryOp = null;
    _connSub?.cancel();
    final old = _client;
    _client = null;
    if (old != null) CompanionFsClient.release(old);

    _device = device;
    _client = CompanionFsClient.acquire(device);
    _bindStatusListener(_client);
    _pairPrompted = false;
    _mtu = 0;
    _connSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected && mounted) {
        _onDisconnected();
      }
    });
    setState(() {
      _dir = '';
      _entries = const [];
      _error = null;
      _status = null;
      _bondState = null;
      _xferDone = 0;
      _xferTotal = 0;
    });
    unawaited(_bootstrap());
  }

  /// 连接断开：中止事务并提示。
  void _onDisconnected() {
    if (!mounted) return;
    _disconnected = true;
    unawaited(_client?.reset());
    setState(() {
      _entries = const [];
      _busy = false;
      _status = LocaleKeys.dbgFsDisconnected.tr;
      _xferDone = 0;
      _xferTotal = 0;
    });
  }

  /// 首次连接：确认加密链路 → 发现服务/订阅通知/MTU → 列根目录。
  Future<void> _bootstrap() async {
    final client = _ensureClient();
    final device = _device;
    if (client == null || device == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = LocaleKeys.dbgFsConnecting.tr;
    });
    try {
      await _ensureEncryption(device);
      await client.prepare();
      if (!mounted) return;
      _disconnected = false;
      setState(() {
        _mtu = client.mtu;
        _status = null;
      });
      await _reloadEntries();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _describeError(e);
          _status = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 设备特征要求加密链路：未配对时提示并调用系统配对。
  Future<void> _ensureEncryption(BluetoothDevice device) async {
    if (!Platform.isAndroid) return;
    BluetoothBondState? state;
    try {
      state = await device.bondState.first.timeout(const Duration(seconds: 3));
    } catch (_) {
      state = null;
    }
    if (!mounted) return;
    setState(() => _bondState = state);
    if (state == BluetoothBondState.bonded || _pairPrompted) return;
    _pairPrompted = true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(LocaleKeys.dbgFsPairTitle.tr),
        content: Text(LocaleKeys.dbgFsPairBody.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(LocaleKeys.dbgFsPairLater.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(LocaleKeys.dbgFsPair.tr),
          ),
        ],
      ),
    );
    if (ok != true) {
      if (mounted) setState(() => _status = LocaleKeys.dbgFsPairNeeded.tr);
      return;
    }
    await _pair(device);
  }

  /// 主动配对（系统弹窗确认）。
  Future<void> _pair(BluetoothDevice device) async {
    if (_pairing) return;
    setState(() => _pairing = true);
    try {
      await device.createBond(timeout: 90);
      final state = await device.bondState.first.timeout(
        const Duration(seconds: 5),
      );
      if (mounted) setState(() => _bondState = state);
      await AppLog.i(_tag, '配对完成 state=${state.name}');
    } catch (e) {
      await AppLog.w(_tag, '配对失败：$e');
      if (mounted) {
        setState(
          () => _error = LocaleKeys.dbgFsPairFailed.trParams({'error': '$e'}),
        );
      }
    } finally {
      if (mounted) setState(() => _pairing = false);
    }
  }

  /// 断线后重连并重新初始化。
  Future<void> _reconnect() async {
    final device = _device;
    if (device == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = LocaleKeys.dbgFsConnecting.tr;
    });
    try {
      await BleManager().connect(device);
      await _ensureClient()?.reset();
      await _bootstrap();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _describeError(e);
          _status = null;
        });
      }
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  /// 取当前设备的 FS 客户端；被看门狗丢弃后按需重新获取。
  CompanionFsClient? _ensureClient() {
    final device = _device;
    if (device == null) return null;
    final existing = _client;
    if (existing != null) {
      _bindStatusListener(existing);
      return existing;
    }
    final created = CompanionFsClient.acquire(device);
    _client = created;
    _bindStatusListener(created);
    return created;
  }

  /// 重新列当前目录。
  Future<void> _reloadEntries() async {
    final client = _client;
    if (client == null) return;
    final entries = await client.list(_dir);
    entries.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    if (!mounted) return;
    setState(() => _entries = entries);
  }

  /// 手动刷新（路径栏按钮）。
  Future<void> _refresh() async {
    if (!mounted || _busy) return;
    _disconnected = false;
    setState(() {
      _busy = true;
      _error = null;
      if (_status == LocaleKeys.dbgFsDisconnected.tr) _status = null;
    });
    try {
      await _reloadEntries();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _describeError(e);
          _retryOp = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 执行一次操作：进度/忙碌/错误统一处理，结束后刷新目录。
  ///
  /// [retry] 非空时错误卡片上出现「重试」，[watchStall] 为传输类操作开启
  /// 「无进度即中止」看门狗，避免链路断开后一直卡在进度态。
  Future<void> _runOp(
    String label,
    Future<void> Function() action, {
    Future<void> Function()? retry,
    bool watchStall = false,
  }) async {
    if (!mounted || _busy) return;
    final opId = ++_opId;
    setState(() {
      _busy = true;
      _status = label;
      _error = null;
      _retryOp = null;
      _xferDone = 0;
      _xferTotal = 0;
    });
    if (watchStall) _armStallWatchdog(opId, retry);
    try {
      await action();
      if (opId != _opId) return; // 已被看门狗中止
      await _reloadEntries();
    } catch (e) {
      if (!mounted || opId != _opId) return;
      unawaited(AppLog.w(_tag, '操作失败：$e'));
      setState(() {
        _error = _describeError(e);
        _status = null;
        _retryOp = retry;
      });
    } finally {
      if (opId == _opId) {
        _stallWatchdog?.cancel();
        _stallWatchdog = null;
        if (mounted) {
          setState(() {
            _busy = false;
            _xferDone = 0;
            _xferTotal = 0;
          });
        }
      }
    }
  }

  /// 开启传输看门狗：[_stallTimeout] 没有新进度就中止并给出「重试」。
  void _armStallWatchdog(int opId, Future<void> Function()? retry) {
    _stallWatchdog?.cancel();
    _lastProgressAt = DateTime.now();
    _stallWatchdog = Timer.periodic(const Duration(seconds: 5), (timer) {
      if (!mounted || opId != _opId) {
        timer.cancel();
        return;
      }
      if (DateTime.now().difference(_lastProgressAt) < _stallTimeout) return;
      timer.cancel();
      _stallWatchdog = null;
      unawaited(_abortStalledTransfer(opId, retry));
    });
  }

  /// 传输卡死：作废本次操作、丢弃可能卡在 write 上的客户端，提示可重试。
  Future<void> _abortStalledTransfer(
    int opId,
    Future<void> Function()? retry,
  ) async {
    if (!mounted || opId != _opId) return;
    _opId++; // 迟到的进度/结果回调全部失效
    await AppLog.w(_tag, '传输 ${_stallTimeout.inSeconds}s 无进度，判定卡死并中止');
    final client = _client;
    _client = null;
    _bindStatusListener(null);
    if (client != null) CompanionFsClient.release(client);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _xferDone = 0;
      _xferTotal = 0;
      _status = null;
      _error = LocaleKeys.dbgFsErrStall.trParams({
        's': '${_stallTimeout.inSeconds}',
      });
      _retryOp = retry;
    });
  }

  /// 记录传输进度时间（看门狗只看「有没有前进」）。
  void _touchProgress() {
    _lastProgressAt = DateTime.now();
  }

  /// 重试前确保已连接：断链时先重连，再重走原操作（上传从 WRITE_OPEN 续传）。
  Future<void> _retryWithConnection(Future<void> Function() action) async {
    if (_busy) return;
    if (!_isConnected) {
      await _reconnect();
      if (!_isConnected) return;
    }
    await action();
  }

  /// 点击错误卡片上的「重试」。
  void _runRetry() {
    final retry = _retryOp;
    if (retry == null || _busy) return;
    setState(() {
      _error = null;
      _retryOp = null;
    });
    unawaited(retry());
  }

  /// 开关周期读取：开启后立即跑一轮，之后每 60 s 一轮。
  void _togglePeriodic(bool enabled) {
    _periodicTimer?.cancel();
    _periodicTimer = null;
    if (!enabled) {
      setState(() => _periodicOn = false);
      unawaited(
        AppLog.i(
          _tag,
          'periodic_stop ok=$_periodicOk fail=$_periodicFail '
          'skip=$_periodicSkip notify=${_client?.notifyCount ?? 0}',
        ),
      );
      return;
    }
    if (_device == null) return;
    setState(() => _periodicOn = true);
    unawaited(
      AppLog.i(
        _tag,
        'periodic_start interval=${_periodicIntervalSec}s '
        'path=$_runFilePath size=dynamic',
      ),
    );
    _periodicTimer = Timer.periodic(
      const Duration(seconds: _periodicIntervalSec),
      (_) => unawaited(_runPeriodicRound()),
    );
    unawaited(_runPeriodicRound());
  }

  /// 执行一轮周期读取：LIST / + STAT 当前大小 + READ /settings/run。
  ///
  /// 成功条件 = 实收字节数 == 当轮 STAT 大小；短读由客户端续读补齐并计
  /// retry。CRC32 只显示/记录；连续两轮 CRC 一致额外标「稳定」，不作为
  /// 失败条件。任何手动操作（[_busy]）期间跳过并计数；读取走客户端串行
  /// 队列，不会与上传/下载并发。断链时复用 [_reconnect] 重连一次再读。
  Future<void> _runPeriodicRound() async {
    if (!mounted || !_periodicOn || _periodicRunning) return;
    if (_busy) {
      _periodicSkip++;
      if (mounted) setState(() {});
      unawaited(
        AppLog.i(
          _tag,
          'periodic_skip reason=busy ok=$_periodicOk fail=$_periodicFail '
          'skip=$_periodicSkip',
        ),
      );
      return;
    }
    _periodicRunning = true;
    if (mounted) setState(() {});
    final stopwatch = Stopwatch()..start();
    var result = '';
    try {
      if (!_isConnected) {
        unawaited(AppLog.i(_tag, 'periodic reconnect before round'));
        await _reconnect();
        if (!_isConnected) {
          throw const CompanionFsUnavailableException('设备未连接');
        }
      }
      final client = _ensureClient();
      if (client == null) {
        throw const CompanionFsUnavailableException('没有可用设备');
      }
      final probe = await client.probeListAndRead(_runFilePath);
      final crcText = '0x${probe.crc.toRadixString(16).padLeft(8, '0')}';
      if (probe.data.length != probe.size) {
        throw CompanionFsException(
          '读回 ${probe.data.length} B，当前大小 ${probe.size} B',
        );
      }
      stopwatch.stop();
      _periodicOk++;
      _periodicRounds++;
      final previousCrc = _periodicLastCrc;
      final stable = previousCrc != null && previousCrc == probe.crc;
      _periodicLastCrc = probe.crc;
      _periodicLastSize = probe.size;
      _periodicLastRetries = probe.retries;
      result = LocaleKeys.dbgFsPeriodicResultOk.trParams({
        'size': '${probe.size}',
        'crc': crcText,
        'retry': '${probe.retries}',
        'stable': stable ? ' · ${LocaleKeys.dbgFsPeriodicStable.tr}' : '',
        'ms': '${stopwatch.elapsedMilliseconds}',
      });
      unawaited(
        AppLog.i(
          _tag,
          'periodic_ok round=$_periodicRounds list=${probe.rootEntries.length} '
          'path=$_runFilePath size=${probe.size} '
          'got=${probe.data.length} crc=$crcText retry=${probe.retries} '
          'stable=${stable ? 1 : 0} ms=${stopwatch.elapsedMilliseconds} '
          'notify=${client.statusSnapshot.notifyCount}',
        ),
      );
    } catch (e) {
      stopwatch.stop();
      _periodicFail++;
      _periodicLastCrc = null;
      result = LocaleKeys.dbgFsPeriodicResultFail.trParams({
        'error': _describeError(e),
        'ms': '${stopwatch.elapsedMilliseconds}',
      });
      unawaited(
        AppLog.w(
          _tag,
          'periodic_fail path=$_runFilePath error=$e '
          'ms=${stopwatch.elapsedMilliseconds} '
          'notify=${_client?.notifyCount ?? 0}',
        ),
      );
    } finally {
      stopwatch.stop();
      if (mounted) {
        setState(() {
          _periodicRunning = false;
          _periodicLastMs = stopwatch.elapsedMilliseconds;
          _periodicLastResult = result;
        });
      } else {
        _periodicRunning = false;
      }
    }
  }

  /// 进入目录。
  Future<void> _enter(CompanionFsEntry entry) async {
    if (!entry.isDir || _busy) return;
    setState(() {
      _dir = CompanionFs.joinRel(_dir, entry.name);
      _entries = const [];
      _error = null;
    });
    await _refresh();
  }

  /// 返回上一级。
  Future<void> _up() async {
    if (_dir.isEmpty || _busy) return;
    setState(() {
      _dir = CompanionFs.parentRel(_dir);
      _entries = const [];
      _error = null;
    });
    await _refresh();
  }

  /// 下载文件到 App 文档目录（`ble_fs/<name>`，先写 `.part`）。
  Future<void> _download(CompanionFsEntry entry) async {
    if (entry.isDir || _busy) return;
    await _downloadFile(CompanionFs.joinRel(_dir, entry.name), entry.name);
  }

  /// 按相对路径下载；失败后可「重试」，从本地 `.part` 长度继续。
  Future<void> _downloadFile(String full, String rawName) async {
    final client = _ensureClient();
    if (client == null) return;
    await _runOp(
      LocaleKeys.dbgFsDownloading.trParams({'name': rawName}),
      () async {
        final stat = await client.stat(full);
        if (stat.type != CompanionFs.entryFile) {
          throw const CompanionFsException('目标不是普通文件', status: 21);
        }
        final total = stat.size;
        final docs = await getApplicationDocumentsDirectory();
        final dir = Directory(p.join(docs.path, 'ble_fs'));
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final name = _safeLocalName(rawName);
        final part = File(p.join(dir.path, '$name.part'));
        final target = File(p.join(dir.path, name));

        var offset = 0;
        var crc = 0;
        if (await part.exists()) {
          final length = await part.length();
          if (length <= total) {
            // 续传：设备 READ 不回 CRC，这里只按已落盘前缀继续累计整文件
            // CRC32；协议里的 CRC 校验在 WRITE_CLOSE（上传提交）上。
            offset = length;
            if (offset > 0) {
              crc = CompanionFs.crc32Part(await part.readAsBytes());
            }
          } else {
            await part.delete();
          }
        }
        if (offset > 0) {
          await AppLog.i(_tag, '续传下载 $full offset=$offset/$total');
        }

        final raf = await part.open(
          mode: offset > 0 ? FileMode.append : FileMode.write,
        );
        try {
          await client.readTo(
            full,
            total: total,
            offset: offset,
            onChunk: (chunk, done) async {
              await raf.writeFrom(chunk);
              crc = CompanionFs.crc32Part(chunk, crc);
              _touchProgress();
              if (mounted) {
                setState(() => _xferDone = done);
              }
            },
            onProgress: (done, all) {
              _touchProgress();
              if (!mounted) return;
              setState(() {
                _xferDone = done;
                _xferTotal = all;
              });
            },
          );
          await raf.flush();
        } finally {
          await raf.close();
        }

        final length = await part.length();
        if (length != total) {
          throw CompanionFsException('下载长度不符：$length/$total（.part 已保留）');
        }
        if (await target.exists()) {
          await target.delete();
        }
        await part.rename(target.path);
        if (!mounted) return;
        setState(() {
          _status = LocaleKeys.dbgFsDownloaded.trParams({
            'path': target.path,
            'crc': '0x${crc.toRadixString(16).padLeft(8, '0')}',
          });
        });
        await AppLog.i(
          _tag,
          '下载完成 $full → ${target.path} size=$total '
          'crc=0x${crc.toRadixString(16).padLeft(8, '0')}',
        );
      },
      retry: () => _retryWithConnection(() => _downloadFile(full, rawName)),
      watchStall: true,
    );
  }

  /// 选择本地文件并上传到当前目录（支持 `.part` 续传）。
  Future<void> _upload() async {
    if (_busy || _ensureClient() == null) return;
    final XFile? picked = await openFile();
    if (!mounted || picked == null) return;
    final String name;
    try {
      name = picked.name.isNotEmpty
          ? p.basename(picked.name)
          : p.basename(picked.path);
    } catch (_) {
      return;
    }
    if (!_isValidName(name)) {
      setState(() => _error = LocaleKeys.dbgFsInvalidName.tr);
      return;
    }
    final List<int> bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = LocaleKeys.dbgFsOpFailed.trParams({'error': '$e'}),
      );
      return;
    }
    if (!mounted) return;
    await _uploadBytes(CompanionFs.joinRel(_dir, name), name, bytes);
  }

  /// 上传已读入内存的文件；重试时重新走 WRITE_OPEN（设备按 `.part` 续传）。
  Future<void> _uploadBytes(String dest, String name, List<int> bytes) async {
    final client = _ensureClient();
    if (client == null) return;
    await _runOp(
      LocaleKeys.dbgFsUploading.trParams({'name': name}),
      () async {
        await client.upload(
          dest,
          bytes,
          resume: true,
          onProgress: (done, total) {
            _touchProgress();
            if (!mounted) return;
            setState(() {
              _xferDone = done;
              _xferTotal = total;
            });
          },
        );
        if (!mounted) return;
        setState(() {
          _status = LocaleKeys.dbgFsUploaded.trParams({
            'name': name,
            'size': _formatSize(bytes.length),
          });
        });
        await AppLog.i(_tag, '上传完成 $dest ${bytes.length} B');
      },
      retry: () => _retryWithConnection(() => _uploadBytes(dest, name, bytes)),
      watchStall: true,
    );
  }

  /// 新建目录。
  Future<void> _mkdir() async {
    if (_busy) return;
    final name = await _promptName(
      title: LocaleKeys.dbgFsNewFolderTitle.tr,
      hint: LocaleKeys.dbgFsNewFolderHint.tr,
      confirmText: LocaleKeys.dbgFsCreate.tr,
    );
    // 对话框返回时页面可能已卸载 / 用户已离开。
    if (!mounted || name == null || name.isEmpty) return;
    if (!_isValidName(name)) {
      setState(() => _error = LocaleKeys.dbgFsInvalidName.tr);
      return;
    }
    final client = _ensureClient();
    if (client == null) return;
    final full = CompanionFs.joinRel(_dir, name);
    await _runOp(LocaleKeys.dbgFsMkdir.tr, () async {
      await client.mkdir(full);
      if (mounted) {
        setState(() {
          _status = LocaleKeys.dbgFsMkdirDone.trParams({'name': name});
        });
      }
    });
  }

  /// 重命名当前目录下的条目（只改最后一段名字）。
  Future<void> _rename(CompanionFsEntry entry) async {
    if (_busy) return;
    final name = await _promptName(
      title: LocaleKeys.dbgFsRenameTitle.tr,
      hint: LocaleKeys.dbgFsRenameHint.tr,
      initial: entry.name,
      confirmText: LocaleKeys.dbgFsApply.tr,
    );
    if (!mounted || name == null || name.isEmpty || name == entry.name) return;
    if (!_isValidName(name)) {
      setState(() => _error = LocaleKeys.dbgFsInvalidName.tr);
      return;
    }
    final client = _ensureClient();
    if (client == null) return;
    final from = CompanionFs.joinRel(_dir, entry.name);
    final to = CompanionFs.joinRel(_dir, name);
    await _runOp(LocaleKeys.dbgFsRename.tr, () async {
      await client.rename(from, to);
      if (mounted) {
        setState(() {
          _status = LocaleKeys.dbgFsRenamed.trParams({'name': name});
        });
      }
    });
  }

  /// 删除文件 / 空目录。
  Future<void> _delete(CompanionFsEntry entry) async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(LocaleKeys.dbgFsDelete.tr),
        content: Text(
          entry.isDir
              ? LocaleKeys.dbgFsDeleteDirBody.trParams({'name': entry.name})
              : LocaleKeys.dbgFsDeleteFileBody.trParams({
                  'name': entry.name,
                  'size': _formatSize(entry.size),
                }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(LocaleKeys.cancel.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(LocaleKeys.dbgFsDelete.tr),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    final client = _ensureClient();
    if (client == null) return;
    final full = CompanionFs.joinRel(_dir, entry.name);
    await _runOp(LocaleKeys.dbgFsDelete.tr, () async {
      await client.delete(full);
      if (mounted) {
        setState(() {
          _status = LocaleKeys.dbgFsDeleted.trParams({'name': entry.name});
        });
      }
    });
  }

  /// 单行文本输入对话框；取消返回 null。
  ///
  /// 输入框控制器由 [_NamePromptDialog] 自己持有并在其 `dispose` 里释放：
  /// 若在 `showDialog` 返回后立刻 `dispose`，路由退场动画期间 TextField 仍会
  /// 重建并访问控制器，触发 “TextEditingController used after being
  /// disposed”，进而把元素树弄脏（表现为 framework.dart `_dependents.isEmpty`
  /// 断言崩溃）。
  Future<String?> _promptName({
    required String title,
    required String hint,
    required String confirmText,
    String initial = '',
  }) async {
    if (!mounted) return null;
    return showDialog<String>(
      context: context,
      builder: (_) => _NamePromptDialog(
        title: title,
        hint: hint,
        confirmText: confirmText,
        cancelText: LocaleKeys.cancel.tr,
        initial: initial,
      ),
    );
  }

  /// 名称合法性：非空、不含路径分隔符、不是 `.` / `..`。
  bool _isValidName(String name) {
    final value = name.trim();
    if (value.isEmpty || value == '.' || value == '..') return false;
    if (value.contains('/') || value.contains('\\')) return false;
    return true;
  }

  /// 本地保存文件名（避免路径穿越）。
  String _safeLocalName(String name) {
    final value = name.replaceAll('/', '_').replaceAll('\\', '_').trim();
    return value.isEmpty ? 'file' : value;
  }

  /// 统一错误文案：EIO / 断链 / 超时给可读原因 + 后续动作提示。
  String _describeError(Object error) {
    if (error is CompanionFsUnavailableException) {
      return LocaleKeys.dbgFsErrLink.trParams({'error': '$error'});
    }
    if (error is CompanionFsException) {
      final text = '$error';
      if (error.status == 5) {
        // 设备侧 EIO：多为链路丢帧 / 设备缓冲不足，重试从 .part 续传。
        return LocaleKeys.dbgFsErrEio.trParams({'error': text});
      }
      if (error.message.contains('超时')) {
        return LocaleKeys.dbgFsErrTimeout.trParams({'error': text});
      }
      return LocaleKeys.dbgFsOpFailed.trParams({'error': text});
    }
    if (error is TimeoutException) {
      return LocaleKeys.dbgFsErrTimeout.trParams({'error': '$error'});
    }
    return LocaleKeys.dbgFsOpFailed.trParams({'error': '$error'});
  }

  /// 人类可读大小。
  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  /// mtime（秒）→ `YYYY-MM-DD HH:mm`；0 表示设备未提供。
  String _formatTime(int seconds) {
    if (seconds <= 0) return '';
    final local = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  /// 当前设备展示名。
  String get _deviceLabel {
    final device = _device;
    if (device == null) return LocaleKeys.dbgFsNoDevice.tr;
    if (device.platformName.isNotEmpty) return device.platformName;
    return device.remoteId.str;
  }

  /// 是否已连接（可操作）。
  bool get _isConnected {
    final device = _device;
    if (device == null) return false;
    return _connected.any((d) => d.remoteId.str == device.remoteId.str);
  }

  /// 当前目录文件总大小。
  int get _totalSize {
    var bytes = 0;
    for (final entry in _entries) {
      if (!entry.isDir) bytes += entry.size;
    }
    return bytes;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              LocaleKeys.dbgFsTitle.tr,
              style: const TextStyle(fontSize: 18, color: Colors.white),
            ),
            Text(
              _subtitle,
              style: const TextStyle(
                fontSize: 12,
                color: Colors.white70,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: LocaleKeys.dbgFsPair.tr,
            onPressed: !_isConnected || _pairing ? null : _showPairing,
            icon: Icon(
              _bondState == BluetoothBondState.bonded
                  ? Icons.lock
                  : Icons.lock_open,
            ),
          ),
          IconButton(
            tooltip: LocaleKeys.refresh.tr,
            onPressed: _isConnected && !_busy ? _refresh : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_connected.length > 1) _buildDeviceSelector(),
          _buildStatusCard(),
          _buildPeriodicCard(),
          _buildPathBar(),
          if (_busy && _xferTotal > 0)
            LinearProgressIndicator(
              value: (_xferDone / _xferTotal).clamp(0.0, 1.0),
            )
          else if (_busy)
            const LinearProgressIndicator(minHeight: 2),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Text(
                _status!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: DebuggerTheme.textSecondary,
                ),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Material(
                color: const Color(0xFFFFEBEE),
                borderRadius: BorderRadius.circular(8),
                child: ListTile(
                  dense: true,
                  leading: const Icon(
                    Icons.error_outline,
                    color: Color(0xFFC62828),
                    size: 20,
                  ),
                  title: Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFFB71C1C),
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_retryOp != null)
                        TextButton(
                          onPressed: _busy ? null : _runRetry,
                          child: Text(LocaleKeys.dbgFsRetry.tr),
                        ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _error = null;
                          _retryOp = null;
                        }),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  /// AppBar 副标题：设备 + MTU + 配对/连接状态。
  String get _subtitle {
    final device = _device;
    if (device == null) return LocaleKeys.dbgFsNoDevice.tr;
    if (!_isConnected) return LocaleKeys.dbgFsDisconnected.tr;
    final parts = <String>[
      _deviceLabel,
      if (_mtu > 0) LocaleKeys.dbgFsMtu.trParams({'mtu': '$_mtu'}),
      if (_bondState != null)
        _bondState == BluetoothBondState.bonded
            ? LocaleKeys.dbgFsPaired.tr
            : LocaleKeys.dbgFsUnpaired.tr,
    ];
    return parts.join(' · ');
  }

  /// 多设备时的切换下拉。
  Widget _buildDeviceSelector() {
    final ids = {for (final d in _connected) d.remoteId.str};
    final current = _device?.remoteId.str;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: Material(
        color: DebuggerTheme.cardBg,
        elevation: 1.5,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              value: current != null && ids.contains(current) ? current : null,
              hint: Text(LocaleKeys.dbgFsSelectDevice.tr),
              items: [
                for (final device in _connected)
                  DropdownMenuItem<String>(
                    value: device.remoteId.str,
                    child: Text(
                      device.platformName.isNotEmpty
                          ? device.platformName
                          : device.remoteId.str,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (id) {
                if (id == null) return;
                final device = _connected.firstWhere(
                  (d) => d.remoteId.str == id,
                );
                _bind(device);
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 0xFF11/0xFF12 设备状态卡片。
  Widget _buildStatusCard() {
    final snapshot = _client?.statusSnapshot ?? CompanionStatusSnapshot.empty;
    final status = snapshot.status;
    final raw = snapshot.raw;
    final version = snapshot.protoVersion;
    final children = <Widget>[
      Row(
        children: [
          const Icon(
            Icons.monitor_heart_outlined,
            size: 18,
            color: DebuggerTheme.primary,
          ),
          const SizedBox(width: 6),
          Text(
            LocaleKeys.dbgFsDevStatus.tr,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: DebuggerTheme.textPrimary,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: snapshot.subscribed
                  ? const Color(0xFFE8F5E9)
                  : const Color(0xFFF0F0F0),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              snapshot.subscribed
                  ? LocaleKeys.dbgFsStatusSubscribed.tr
                  : LocaleKeys.dbgFsStatusNotSubscribed.tr,
              style: TextStyle(
                fontSize: 10,
                color: snapshot.subscribed
                    ? const Color(0xFF2E7D32)
                    : DebuggerTheme.textSecondary,
              ),
            ),
          ),
          const Spacer(),
          Text(
            version == null
                ? 'FF11 -'
                : 'FF11 0x${version.toRadixString(16).padLeft(4, '0')}',
            style: const TextStyle(
              fontSize: 11,
              color: DebuggerTheme.textSecondary,
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      Text(
        raw == null
            ? LocaleKeys.dbgFsStatusEmpty.tr
            : 'FF12 ${raw.length} B  ${_hexBytes(raw)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 10.5,
          fontFamily: 'monospace',
          color: DebuggerTheme.textPrimary,
        ),
      ),
      const SizedBox(height: 2),
      Text(
        'notify ${snapshot.notifyCount} · '
        '${LocaleKeys.dbgFsLastNotify.tr} '
        '${_formatClock(snapshot.lastNotifyAt)}',
        style: const TextStyle(
          fontSize: 11,
          color: DebuggerTheme.textSecondary,
        ),
      ),
    ];
    if (status != null) {
      children.add(
        Text(
          'flags ${_statusFlagText(status.flags)} · '
          '${LocaleKeys.dbgFsBattery.tr}: '
          '${status.batteryKnown ? '${status.batteryPct}%' : '-'} · '
          '${LocaleKeys.dbgFsUptime.tr}: ${status.uptimeSec}s · '
          '${LocaleKeys.dbgFsStorageFree.tr}: '
          '${status.storageKnown ? '${status.storageFreeKb} KB' : '-'} · '
          'GNSS ${status.gnssRxCount} · ctrl 0x'
          '${status.lastCtrlOp.toRadixString(16).padLeft(2, '0')}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 11,
            color: DebuggerTheme.textSecondary,
          ),
        ),
      );
    }
    final bdAddr = status?.bdAddr;
    if (bdAddr != null) {
      children.add(
        Text(
          'BD_ADDR $bdAddr',
          style: const TextStyle(
            fontSize: 11,
            fontFamily: 'monospace',
            color: DebuggerTheme.textSecondary,
          ),
        ),
      );
    }
    final mesh = status?.hasMesh == true ? status : null;
    if (mesh != null) {
      children.add(
        Text(
          'Mesh 开关 ${mesh.switchOn} (${mesh.switchLightness}) · '
          '灯 ${mesh.lampOn} (${mesh.lampLightness}) · '
          'seq ${mesh.meshSeq}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 11,
            color: DebuggerTheme.textSecondary,
          ),
        ),
      );
    }
    return _buildCard(
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }

  /// 周期读取卡片：开关 + 成功/失败/跳过统计 + 最后一轮结果。
  Widget _buildPeriodicCard() {
    return _buildCard(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Switch(
                value: _periodicOn,
                onChanged: _device == null ? null : _togglePeriodic,
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      LocaleKeys.dbgFsPeriodic.tr,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: DebuggerTheme.textPrimary,
                      ),
                    ),
                    Text(
                      LocaleKeys.dbgFsPeriodicHint.tr,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10.5,
                        color: DebuggerTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (_periodicRunning)
                const Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
          Text(
            '${LocaleKeys.dbgFsPeriodicOk.tr} $_periodicOk · '
            '${LocaleKeys.dbgFsPeriodicFail.tr} $_periodicFail · '
            '${LocaleKeys.dbgFsPeriodicSkip.tr} $_periodicSkip · '
            'retry $_periodicLastRetries · '
            '${_periodicLastSize == null ? '' : '$_periodicLastSize B · '}'
            '${LocaleKeys.dbgFsPeriodicLast.tr} '
            '${_periodicLastMs == null ? '-' : '$_periodicLastMs ms'}',
            style: const TextStyle(
              fontSize: 11,
              color: DebuggerTheme.textSecondary,
            ),
          ),
          Text(
            _periodicLastResult ?? LocaleKeys.dbgFsPeriodicIdle.tr,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 10.5,
              fontFamily: 'monospace',
              color: DebuggerTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// 统一卡片外观。
  Widget _buildCard(Widget child) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: Material(
        color: DebuggerTheme.cardBg,
        elevation: 1.5,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: child,
        ),
      ),
    );
  }

  /// 连续小写 hex（与板端日志一致）。
  String _hexBytes(List<int> data) =>
      data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// `HH:mm:ss`；未收到过通知显示 `-`。
  String _formatClock(DateTime? time) {
    if (time == null) return '-';
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  /// COMPANION_STATUS_* 位图 → `0x0006 GPS_PHONE|GPS_INTERNAL`。
  String _statusFlagText(int flags) {
    final names = <String>[
      if ((flags & 0x0001) != 0) 'RECORDING',
      if ((flags & 0x0002) != 0) 'GPS_PHONE',
      if ((flags & 0x0004) != 0) 'GPS_INTERNAL',
      if ((flags & 0x0008) != 0) 'STORAGE_FULL',
      if ((flags & 0x0010) != 0) 'FS_BUSY',
      if ((flags & 0x0020) != 0) 'USB_MTP_BUSY',
      if ((flags & 0x0040) != 0) 'MOVING',
      if ((flags & 0x0100) != 0) 'SENSOR_HR',
      if ((flags & 0x0200) != 0) 'SENSOR_CSC',
      if ((flags & 0x0400) != 0) 'SENSOR_CPS',
    ];
    final hex = '0x${flags.toRadixString(16).padLeft(4, '0')}';
    return names.isEmpty ? hex : '$hex ${names.join('|')}';
  }

  /// 路径栏：上一级 + 当前路径 + 上传/新建目录。
  Widget _buildPathBar() {
    final enabled = _isConnected && !_busy;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: Material(
        color: DebuggerTheme.cardBg,
        elevation: 1.5,
        borderRadius: BorderRadius.circular(10),
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: LocaleKeys.dbgFsUp.tr,
                  onPressed: enabled && _dir.isNotEmpty ? _up : null,
                  icon: const Icon(Icons.arrow_upward),
                  color: DebuggerTheme.primary,
                ),
                Expanded(
                  child: Text(
                    CompanionFs.displayPath(_dir),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontFamily: 'monospace',
                      color: DebuggerTheme.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: LocaleKeys.dbgFsUpload.tr,
                  onPressed: enabled ? _upload : null,
                  icon: const Icon(Icons.upload_file),
                  color: DebuggerTheme.primary,
                ),
                IconButton(
                  tooltip: LocaleKeys.dbgFsMkdir.tr,
                  onPressed: enabled ? _mkdir : null,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  color: DebuggerTheme.primary,
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(
                children: [
                  Text(
                    LocaleKeys.dbgFsItemCount.trParams({
                      'n': '${_entries.length}',
                    }),
                    style: const TextStyle(
                      fontSize: 12,
                      color: DebuggerTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (_entries.isNotEmpty)
                    Expanded(
                      child: Text(
                        LocaleKeys.dbgFsTotalSize.trParams({
                          'size': _formatSize(_totalSize),
                        }),
                        style: const TextStyle(
                          fontSize: 12,
                          color: DebuggerTheme.textSecondary,
                        ),
                      ),
                    ),
                  if (_mtu > 0)
                    Text(
                      LocaleKeys.dbgFsMtu.trParams({'mtu': '$_mtu'}),
                      style: const TextStyle(
                        fontSize: 11,
                        color: DebuggerTheme.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 页面主体：未连接 / 未就绪 / 空目录 / 条目列表。
  Widget _buildBody() {
    if (_device == null) {
      return _buildEmpty(
        icon: Icons.folder_off_outlined,
        title: LocaleKeys.dbgFsNoDevice.tr,
        hint: LocaleKeys.dbgFsNoDeviceHint.tr,
      );
    }
    if (!_isConnected) {
      return _buildEmpty(
        icon: Icons.bluetooth_disabled,
        title: LocaleKeys.dbgFsDisconnected.tr,
        hint: LocaleKeys.dbgFsDisconnectedHint.tr,
        action: FilledButton(
          onPressed: _reconnect,
          child: Text(LocaleKeys.dbgFsReconnect.tr),
        ),
      );
    }
    if (_entries.isEmpty) {
      if (_busy) {
        return const Center(child: CircularProgressIndicator());
      }
      if (_error != null) {
        return _buildEmpty(
          icon: Icons.cloud_off_outlined,
          title: LocaleKeys.dbgFsNoService.tr,
          hint: _error!,
        );
      }
      return _buildEmpty(
        icon: Icons.folder_open_outlined,
        title: LocaleKeys.dbgFsEmptyDir.tr,
        hint: LocaleKeys.dbgFsEmptyDirHint.tr,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
      itemCount: _entries.length + (_dir.isEmpty ? 0 : 1),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        if (_dir.isNotEmpty && index == 0) {
          return _buildUpTile();
        }
        final entry = _entries[_dir.isEmpty ? index : index - 1];
        return _buildEntryTile(entry);
      },
    );
  }

  /// `..` 行（根目录不显示）。
  Widget _buildUpTile() {
    return Material(
      color: DebuggerTheme.cardBg,
      elevation: 1.5,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _busy ? null : _up,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              Icon(
                Icons.drive_folder_upload_outlined,
                color: Color(0xFF9E9E9E),
              ),
              SizedBox(width: 12),
              Text(
                '..',
                style: TextStyle(
                  fontSize: 15,
                  fontFamily: 'monospace',
                  color: DebuggerTheme.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 单条文件/目录。
  Widget _buildEntryTile(CompanionFsEntry entry) {
    final time = _formatTime(entry.mtime);
    final subtitle = entry.isDir
        ? LocaleKeys.dbgFsDir.tr
        : (time.isEmpty
              ? _formatSize(entry.size)
              : '${_formatSize(entry.size)} · $time');
    return Material(
      color: DebuggerTheme.cardBg,
      elevation: 1.5,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: entry.isDir && !_busy ? () => _enter(entry) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Row(
            children: [
              Icon(
                entry.isDir
                    ? Icons.folder_outlined
                    : Icons.insert_drive_file_outlined,
                color: entry.isDir
                    ? DebuggerTheme.primary
                    : DebuggerTheme.iconMuted,
                size: 30,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        color: DebuggerTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: DebuggerTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (entry.isDir)
                const Icon(
                  Icons.chevron_right,
                  color: DebuggerTheme.textSecondary,
                ),
              PopupMenuButton<String>(
                tooltip: LocaleKeys.dbgFsMore.tr,
                enabled: !_busy,
                onSelected: (value) {
                  switch (value) {
                    case 'download':
                      _download(entry);
                    case 'rename':
                      _rename(entry);
                    case 'delete':
                      _delete(entry);
                  }
                },
                itemBuilder: (_) => [
                  if (!entry.isDir)
                    PopupMenuItem<String>(
                      value: 'download',
                      child: Row(
                        children: [
                          const Icon(Icons.download_outlined, size: 20),
                          const SizedBox(width: 10),
                          Text(LocaleKeys.dbgFsDownload.tr),
                        ],
                      ),
                    ),
                  PopupMenuItem<String>(
                    value: 'rename',
                    child: Row(
                      children: [
                        const Icon(Icons.edit_outlined, size: 20),
                        const SizedBox(width: 10),
                        Text(LocaleKeys.dbgFsRename.tr),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Row(
                      children: [
                        const Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: Color(0xFFC62828),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          LocaleKeys.dbgFsDelete.tr,
                          style: const TextStyle(color: Color(0xFFC62828)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 空态。
  Widget _buildEmpty({
    required IconData icon,
    required String title,
    required String hint,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 56, color: DebuggerTheme.iconMuted),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(
                fontSize: 16,
                color: DebuggerTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                height: 1.4,
                color: DebuggerTheme.textSecondary,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 16), action],
          ],
        ),
      ),
    );
  }

  /// 配对入口（AppBar 锁图标）。
  Future<void> _showPairing() async {
    final device = _device;
    if (device == null) return;
    if (_bondState == BluetoothBondState.bonded) {
      Get.snackbar(
        LocaleKeys.dbgFsTitle.tr,
        LocaleKeys.dbgFsPaired.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
      return;
    }
    await _pair(device);
    if (!mounted || _bondState != BluetoothBondState.bonded) return;
    // 配对后重试一次初始化（未配对的会话可能已被 Device 拒绝）。
    await _ensureClient()?.reset();
    if (!mounted) return;
    await _bootstrap();
  }
}

/// 单行名称输入对话框。
///
/// 控制器由本组件持有：路由退场动画期间 TextField 仍会重建，若在
/// `showDialog` 返回后立刻 dispose 控制器就会触发
/// “TextEditingController was used after being disposed”，并进一步把元素树
/// 弄脏（framework.dart `_dependents.isEmpty` 断言）。因此只能在
/// [State.dispose] 里释放。
class _NamePromptDialog extends StatefulWidget {
  const _NamePromptDialog({
    required this.title,
    required this.hint,
    required this.confirmText,
    required this.cancelText,
    required this.initial,
  });

  /// 标题。
  final String title;

  /// 输入框提示。
  final String hint;

  /// 确认按钮文案。
  final String confirmText;

  /// 取消按钮文案。
  final String cancelText;

  /// 初始内容。
  final String initial;

  @override
  State<_NamePromptDialog> createState() => _NamePromptDialogState();
}

class _NamePromptDialogState extends State<_NamePromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(hintText: widget.hint),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelText),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmText)),
      ],
    );
  }
}
