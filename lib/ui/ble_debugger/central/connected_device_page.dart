import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_device_session.dart';
import 'package:sifli_companion/ble/ble_gatt_names.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/capsule_toast.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/draggable_send_fab.dart';
import 'package:sifli_companion/utils/cache_data.dart';
import 'package:sifli_companion/utils/download_saver.dart';

/// 连接后主界面：蓝牙服务 / 实时日志 + 底部发送区。
class ConnectedDevicePage extends StatefulWidget {
  /// 创建连接页。
  const ConnectedDevicePage({super.key});

  @override
  State<ConnectedDevicePage> createState() => _ConnectedDevicePageState();
}

/// [ConnectedDevicePage] 的状态：服务树、实时日志与悬浮发送面板。
class _ConnectedDevicePageState extends State<ConnectedDevicePage>
    with SingleTickerProviderStateMixin {
  /// 当前设备（路由传入）。
  BluetoothDevice? _device;

  /// 后台会话（日志 / 发送参数在退页后仍保留）。
  BleDeviceSession? _session;

  /// 已发现的 GATT 服务。
  List<BluetoothService> _services = [];

  /// 是否正在连接 / discover。
  bool _loading = true;

  /// 连接或发现失败信息。
  String? _error;

  /// 「服务 / 日志」双页签。
  late final TabController _tabs;

  /// 发送输入框。
  final _input = TextEditingController();

  /// 日志过滤输入框。
  final _filter = TextEditingController();

  /// 循环发送间隔（ms）输入框。
  final _delayCtrl = TextEditingController(text: '10');

  /// 日志列表滚动控制器（自动滚底）。
  final _logScroll = ScrollController();

  /// 当前选中的写入特征。
  BluetoothCharacteristic? _selected;

  /// 已开启 Notify 的特征 key 集合。
  final Set<String> _notifyingIds = {};

  /// 正在读取的特征 key（显示进度）。
  final Set<String> _readingIds = {};

  /// 特征 id → 最近一次读取的展示文本（属性下方直接显示）。
  final Map<String, String> _lastReadValues = {};

  /// 过滤条件变更时递增，驱动日志 Listenable 刷新。
  final ValueNotifier<int> _filterRevision = ValueNotifier(0);

  /// 会话 + 过滤修订的合并 Listenable。
  Listenable? _logsListenable;

  /// 上次已自动滚动到的日志条数（避免无新日志时重复 jump）。
  int _lastScrolledLogLen = -1;

  /// 悬浮发送面板是否展开（默认收起；两页签共用）。
  bool _sendPanelOpen = false;

  @override
  void initState() {
    super.initState();
    final arg = Get.arguments;
    var initialTab = 0;
    if (arg is BluetoothDevice) {
      _device = arg;
    } else if (arg is Map) {
      final d = arg['device'];
      if (d is BluetoothDevice) _device = d;
      final tab = arg['tab'];
      if (tab is int) initialTab = tab.clamp(0, 1);
    }
    _tabs = TabController(length: 2, vsync: this, initialIndex: initialTab);
    // 不再因切页强制重建发送栏显隐；发送改为悬浮面板。
    final device = _device;
    if (device != null) {
      final session = BleManager().sessionOf(device.remoteId.str);
      _session = session;
      _logsListenable = Listenable.merge([session, _filterRevision]);
      final initialInput = session.sendFormat == BlePayloadFormat.hex
          ? BlePayloadCodec.formatHexInput(session.inputText)
          : session.inputText;
      session.inputText = initialInput;
      _input.text = initialInput;
      _delayCtrl.text = '${session.loopDelayMs}';
      _sendPanelOpen = session.sendPanelExpanded;
      _lastReadValues
        ..clear()
        ..addAll(session.lastReadValues);
      _connectFlow();
    } else {
      _loading = false;
      _error = 'No device';
    }
    _loadPrefs();
  }

  /// 从 KV / 会话加载显示格式、发送格式、写入模式与换行符。
  Future<void> _loadPrefs() async {
    final session = _session;
    final ending = BlePayloadCodec.lineEndingFromKey(
      await CacheData().getString(AppKeys.bleLineEndingKey),
    );
    final deviceId = _device?.remoteId.str;
    BlePayloadFormat display = session?.displayFormat ?? BlePayloadFormat.ascii;
    BlePayloadFormat send = session?.sendFormat ?? BlePayloadFormat.hex;
    BleWriteMode writeMode = session?.writeMode ?? BleWriteMode.withResponse;
    if (deviceId != null) {
      final displayKey = await CacheData().getString(
            '${AppKeys.bleDisplayFormatPrefix}$deviceId',
          ) ??
          await CacheData().getString('${AppKeys.bleFormatPrefix}$deviceId');
      display = _formatFromKey(displayKey) ?? display;
      final sendKey = await CacheData().getString(
        '${AppKeys.bleSendFormatPrefix}$deviceId',
      );
      send = _formatFromKey(sendKey) ?? send;
      final modeKey =
          await CacheData().getString('${AppKeys.bleWriteModePrefix}$deviceId');
      writeMode = _writeModeFromKey(modeKey) ?? writeMode;
    }
    if (session != null) {
      session.lineEnding = ending;
      session.displayFormat = display;
      session.sendFormat = send;
      session.writeMode = writeMode;
      if (send == BlePayloadFormat.hex && mounted) {
        final formatted = BlePayloadCodec.formatHexInput(_input.text);
        if (formatted != _input.text) {
          _input.value = TextEditingValue(
            text: formatted,
            selection: TextSelection.collapsed(offset: formatted.length),
          );
        }
        session.inputText = formatted;
      }
      session.touch();
    }
  }

  /// 保存日志显示解码格式到会话与按设备 KV。
  Future<void> _saveDisplayFormat(BlePayloadFormat format) async {
    final session = _session;
    if (session != null) {
      session.displayFormat = format;
      session.touch();
    }
    final id = _device?.remoteId.str;
    if (id == null) return;
    await CacheData().setString(
      '${AppKeys.bleDisplayFormatPrefix}$id',
      _formatToKey(format),
    );
  }

  /// 保存发送编码格式；切到 HEX 时格式化输入框。
  Future<void> _saveSendFormat(BlePayloadFormat format) async {
    final session = _session;
    if (session != null) {
      session.sendFormat = format;
      if (format == BlePayloadFormat.hex) {
        final formatted = BlePayloadCodec.formatHexInput(_input.text);
        _input.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length),
        );
        session.inputText = formatted;
      }
      session.touch();
    }
    final id = _device?.remoteId.str;
    if (id == null) return;
    await CacheData().setString(
      '${AppKeys.bleSendFormatPrefix}$id',
      _formatToKey(format),
    );
  }

  /// 发送输入变更：HEX 模式自动分组并保持光标；不整页 setState。
  void _onSendInputChanged(String raw) {
    final session = _session;
    if (session == null) return;
    if (session.sendFormat == BlePayloadFormat.hex) {
      final sel = _input.selection.baseOffset;
      final safeSel = sel.clamp(0, raw.length);
      final digitsBefore = raw
          .substring(0, safeSel)
          .replaceAll(RegExp(r'[^0-9a-fA-F]'), '')
          .length;
      final formatted = BlePayloadCodec.formatHexInput(raw);
      final offset =
          BlePayloadCodec.hexCaretForDigitCount(formatted, digitsBefore);
      if (formatted != raw || _input.selection.baseOffset != offset) {
        _input.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: offset),
        );
      }
      session.inputText = formatted;
    } else {
      session.inputText = raw;
    }
    // 不 setState：避免键盘弹出时每个字符重建整页；发送按钮用 ListenableBuilder 刷新。
  }

  /// 保存写入应答模式到会话与 KV。
  Future<void> _saveWriteMode(BleWriteMode mode) async {
    final session = _session;
    if (session != null) {
      session.writeMode = mode;
      session.touch();
    }
    final id = _device?.remoteId.str;
    if (id == null) return;
    await CacheData().setString(
      '${AppKeys.bleWriteModePrefix}$id',
      _writeModeToKey(mode),
    );
  }

  /// 将当前 Notify 特征 UUID 列表写入按设备 KV。
  Future<void> _persistNotifyList() async {
    final id = _device?.remoteId.str;
    if (id == null) return;
    final uuids = _notifyingIds
        .map((k) {
          if (k.startsWith(id)) return k.substring(id.length);
          return k;
        })
        .toList();
    await CacheData().setStringList('${AppKeys.bleNotifyPrefix}$id', uuids);
  }

  /// 会话恢复：请求 MTU、还原写入特征与历史 Notify 订阅。
  Future<void> _restoreSession(List<BluetoothService> services) async {
    final device = _device;
    final session = _session;
    if (device == null || session == null) return;
    final id = device.remoteId.str;

    // 只同步当前协商值，勿再次 requestMtu（Android 已谈高后无法下调，重复请求易固定在最大值）
    session.mtu = device.mtuNow;
    session.appendSys('MTU → ${session.mtu}');

    final notifyUuids =
        await CacheData().getStringList('${AppKeys.bleNotifyPrefix}$id') ?? [];
    final writeCharUuid = session.writeCharUuid ??
        await CacheData().getString('${AppKeys.bleWriteCharPrefix}$id');

    _notifyingIds.clear();
    for (final s in services) {
      for (final c in s.characteristics) {
        final cu = c.uuid.str.toLowerCase();
        if (writeCharUuid != null &&
            (cu == writeCharUuid.toLowerCase() ||
                writeCharUuid.toLowerCase().endsWith(cu)) &&
            (c.properties.write || c.properties.writeWithoutResponse)) {
          _selected = c;
          session.writeCharUuid = c.uuid.str;
        }
        final wantNotify = notifyUuids.any(
          (u) => u.toLowerCase() == cu || u.toLowerCase().endsWith(cu),
        );
        final key = BleManager().charKeyOf(c);
        if (wantNotify && (c.properties.notify || c.properties.indicate)) {
          try {
            if (!BleManager().isNotifying(c)) {
              await BleManager().setNotify(c, true);
            }
            _notifyingIds.add(key);
          } catch (_) {}
        } else if (BleManager().isNotifying(c)) {
          _notifyingIds.add(key);
        }
      }
    }
    if (mounted) setState(() {});
  }

  /// 连接流程：有服务缓存则跳过 discover，否则 connect + discover + 恢复。
  Future<void> _connectFlow() async {
    final device = _device!;
    final session = _session!;
    setState(() {
      _loading = true;
      _error = null;
    });

    // 已连接且会话里有服务缓存：再次进入只恢复 UI，不重复 discover（减卡顿）。
    if (device.isConnected &&
        session.services != null &&
        session.services!.isNotEmpty) {
      _services = session.services!;
      _notifyingIds
        ..clear()
        ..addAll(
          BleManager().notifyingKeys.where((k) => k.startsWith(device.remoteId.str)),
        );
      _selected = session.findWriteCharacteristic();
      if (mounted) {
        setState(() => _loading = false);
      }
      return;
    }

    final isNewLink = device.isConnected == false;
    if (isNewLink) {
      session.appendSys(LocaleKeys.dbgLogConnecting.tr);
    }
    try {
      if (isNewLink) {
        await BleManager().connect(device);
      }
      if (isNewLink) {
        session.appendSys(LocaleKeys.dbgLogConnectedWait.tr);
        session.appendSys(LocaleKeys.dbgLogDiscovering.tr);
      }
      final services = await BleManager().discoverServices(device);
      session.services = services;
      if (isNewLink) {
        session.appendSys(LocaleKeys.dbgLogDiscovered.tr);
      }
      if (!mounted) return;
      setState(() {
        _services = services;
        _loading = false;
      });
      await _restoreSession(services);
    } catch (e) {
      session.appendSys('${LocaleKeys.dbgLogConnectFailed.tr}: $e');
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    // 退出本页不断开；会话日志与循环发送由 BleManager 继续持有。
    final session = _session;
    if (session != null) {
      session.inputText = _input.text;
      session.loopDelayMs = int.tryParse(_delayCtrl.text.trim()) ?? 10;
      session.sendPanelExpanded = _sendPanelOpen;
      session.lastReadValues
        ..clear()
        ..addAll(_lastReadValues);
    }
    CapsuleToast.dismiss();
    _filterRevision.dispose();
    _tabs.dispose();
    _input.dispose();
    _filter.dispose();
    _delayCtrl.dispose();
    _logScroll.dispose();
    super.dispose();
  }

  /// 标题栏设备名。
  String get _deviceName {
    final d = _device;
    if (d == null) return '';
    if (d.platformName.isNotEmpty) return d.platformName;
    return 'BLE';
  }

  /// 设备 MAC / remoteId。
  String get _mac => _device?.remoteId.str ?? '';

  /// 非空会话快捷访问（页面已绑定设备时使用）。
  BleDeviceSession get _s => _session!;

  /// 将日志列表滚到顶（需开启自动滚动且在日志页签）。
  void _scrollLog() {
    if (!(_session?.autoScroll ?? true)) return;
    if (_tabs.index != 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_logScroll.hasClients) return;
      _logScroll.jumpTo(0);
    });
  }

  /// 日志条数增加时触发一次自动滚顶。
  void _maybeAutoScrollLogs() {
    final s = _session;
    if (s == null || !s.autoScroll || _tabs.index != 1) return;
    final len = s.logs.length;
    if (len == _lastScrolledLogLen) return;
    _lastScrolledLogLen = len;
    _scrollLog();
  }

  /// 停止循环发送、断开连接并返回上一页。
  Future<void> _disconnect() async {
    final device = _device;
    final id = device?.remoteId.str;
    if (id != null) {
      BleManager().setLoopSend(id, false);
    }
    // 先退出页面，断开在后台做（带超时），避免写队列堵死时按键无响应。
    if (mounted) Get.back();
    await BleManager().disconnect(device);
  }

  /// 弹出 MTU 输入框并请求协商。
  ///
  /// Android 上若请求值小于当前已协商 MTU，必须断开重连才能生效。
  Future<void> _changeMtu() async {
    final device = _device;
    final session = _session;
    if (device == null || session == null) return;
    final preferredNow =
        await BleManager().preferredMtuFor(device.remoteId.str);
    if (!mounted) return;
    final next = await showDialog<int>(
      context: context,
      builder: (ctx) => _MtuInputDialog(
        initial: preferredNow,
        currentNegotiated: session.mtu,
      ),
    );
    if (!mounted || next == null) return;
    final preferred = next.clamp(23, 517);
    final current = device.mtuNow;
    try {
      if (preferred < current) {
        session.appendSys(
          'MTU $preferred < $current，断开重连以应用…',
        );
        Get.dialog(
          const Center(child: CircularProgressIndicator()),
          barrierDismissible: false,
        );
        final reconnected =
            await BleManager().reconnectWithMtu(device, preferred);
        if (Get.isDialogOpen ?? false) Get.back();
        if (!mounted) return;
        final newSession = BleManager().sessionOf(reconnected.remoteId.str);
        setState(() {
          _device = reconnected;
          _session = newSession;
          _logsListenable = Listenable.merge([newSession, _filterRevision]);
          _services = [];
          _selected = null;
          _notifyingIds.clear();
        });
        newSession.appendSys(
          'MTU request $preferred → negotiated ${newSession.mtu}',
        );
        await _connectFlow();
      } else {
        await BleManager().savePreferredMtu(device.remoteId.str, preferred);
        final negotiated = await device.requestMtu(preferred, predelay: 0.15);
        if (!mounted) return;
        session.mtu = negotiated;
        session.appendSys(
          'MTU request $preferred → negotiated $negotiated',
        );
        setState(() {});
        if (negotiated < preferred) {
          Get.snackbar(
            LocaleKeys.bleSnackbarTitle.tr,
            LocaleKeys.dbgMtuNegotiatedMismatch.trParams({
              'want': '$preferred',
              'got': '$negotiated',
            }),
          );
        }
      }
    } catch (e) {
      if (Get.isDialogOpen ?? false) Get.back();
      if (!mounted) return;
      Get.snackbar(LocaleKeys.bleSnackbarTitle.tr, '$e');
    }
  }

  /// 导出或分享日志；[share] 为 true 走系统分享，否则保存到下载目录。
  Future<void> _exportOrShare({required bool share}) async {
    final session = _session;
    if (session == null) return;
    final mode = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    LocaleKeys.dbgLogExportModeTitle.tr,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(
                  Icons.memory,
                  color: DebuggerTheme.primary,
                ),
                title: Text(LocaleKeys.dbgLogExportRaw.tr),
                subtitle: Text(LocaleKeys.dbgLogExportRawHint.tr),
                onTap: () => Navigator.pop(ctx, true),
              ),
              ListTile(
                leading: const Icon(
                  Icons.text_snippet_outlined,
                  color: DebuggerTheme.primary,
                ),
                title: Text(LocaleKeys.dbgLogExportDisplay.tr),
                subtitle: Text(LocaleKeys.dbgLogExportDisplayHint.tr),
                onTap: () => Navigator.pop(ctx, false),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (!mounted || mode == null) return;

    final logs = session.logs;
    final isRaw = mode;
    final stamp = DateTime.now().millisecondsSinceEpoch;

    if (isRaw) {
      // 真正的二进制载荷（如 0x0D 0x0A = 回车换行），不是 HEX 文本。
      final bytes = _formatRawExportBytes(logs);
      final fileName = 'ble_log_raw_$stamp.bin';
      if (share) {
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/$fileName');
        await file.writeAsBytes(bytes, flush: true);
        if (!mounted) return;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: 'application/octet-stream')],
            subject: LocaleKeys.dbgShareLog.tr,
          ),
        );
        return;
      }
      try {
        final path = await DownloadSaver.saveBytesFile(
          fileName: fileName,
          bytes: bytes,
        );
        if (!mounted) return;
        CapsuleToast.show(
          context,
          LocaleKeys.dbgLogExportSaved.trParams({'path': path}),
        );
      } catch (e) {
        if (!mounted) return;
        CapsuleToast.show(
          context,
          LocaleKeys.dbgLogExportFailed.trParams({'error': '$e'}),
          error: true,
        );
      }
      return;
    }

    final body = _formatDisplayExport(logs, session);
    final fileName = 'ble_log_display_$stamp.txt';
    if (share) {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/$fileName');
      await file.writeAsString(body);
      if (!mounted) return;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/plain')],
          subject: LocaleKeys.dbgShareLog.tr,
        ),
      );
      return;
    }

    try {
      final path = await DownloadSaver.saveTextFile(
        fileName: fileName,
        content: body,
      );
      if (!mounted) return;
      CapsuleToast.show(
        context,
        LocaleKeys.dbgLogExportSaved.trParams({'path': path}),
      );
    } catch (e) {
      if (!mounted) return;
      CapsuleToast.show(
        context,
        LocaleKeys.dbgLogExportFailed.trParams({'error': '$e'}),
        error: true,
      );
    }
  }

  /// 原始数据：按收发时间正序拼接真实字节（无时间戳、无 HEX 转写）。
  static Uint8List _formatRawExportBytes(List<BleLogEntry> logs) {
    final out = BytesBuilder(copy: false);
    // 内存为新→旧，导出按旧→新
    for (final e in logs.reversed) {
      final payload = e.payload;
      if (payload == null || payload.isEmpty) continue;
      out.add(payload);
    }
    return out.takeBytes();
  }

  /// 显示数据：与实时日志当前展示一致（含简化 / 隐藏发送）。
  static String _formatDisplayExport(
    List<BleLogEntry> logs,
    BleDeviceSession session,
  ) {
    final lines = <String>[];
    for (final e in logs) {
      if (!session.showSend && e.kind == BleLogKind.tx) continue;
      lines.add(session.simplify ? e.text : '${e.ts}> ${e.text}');
    }
    return lines.join('\n');
  }

  /// 读取特征并写入会话 RX 日志与 [_lastReadValues]。
  Future<void> _readChar(BluetoothCharacteristic c) async {
    final id = BleManager().charKeyOf(c);
    setState(() => _readingIds.add(id));
    try {
      final bytes = await BleManager().readCharacteristic(c);
      _session?.appendRx(bytes);
      final format = _session?.displayFormat ?? BlePayloadFormat.hex;
      final text = bytes.isEmpty
          ? '(empty)'
          : BlePayloadCodec.decode(bytes, format);
      if (!mounted) return;
      setState(() {
        _lastReadValues[id] = text;
        _readingIds.remove(id);
      });
      _session?.lastReadValues[id] = text;
    } catch (e) {
      if (mounted) {
        setState(() => _readingIds.remove(id));
      }
      Get.snackbar(LocaleKeys.bleSnackbarTitle.tr, '$e');
    }
  }

  /// 开关特征 Notify/Indicate 并持久化列表。
  Future<void> _toggleNotify(BluetoothCharacteristic c) async {
    final id = BleManager().charKeyOf(c);
    final on = !_notifyingIds.contains(id);
    try {
      await BleManager().setNotify(c, on);
      setState(() {
        if (on) {
          _notifyingIds.add(id);
        } else {
          _notifyingIds.remove(id);
        }
      });
      await _persistNotifyList();
    } catch (e) {
      Get.snackbar(LocaleKeys.bleSnackbarTitle.tr, '$e');
    }
  }

  /// 选中写入特征并展开发送面板。
  Future<void> _selectForWrite(BluetoothCharacteristic c) async {
    setState(() {
      _selected = c;
      _sendPanelOpen = true;
    });
    final session = _session;
    final deviceId = _device?.remoteId.str;
    if (session != null) {
      session.writeCharUuid = c.uuid.str;
      session.sendPanelExpanded = true;
    }
    if (deviceId != null) {
      await CacheData().setString(
        '${AppKeys.bleWriteCharPrefix}$deviceId',
        c.uuid.str,
      );
    }
  }

  /// 展示胶囊提示。
  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    CapsuleToast.show(context, message, error: error);
  }

  /// 按会话参数发送一次（记入发送历史）。
  Future<void> _sendOnce() async {
    final session = _session;
    final id = _device?.remoteId.str;
    if (session == null || id == null) return;
    if (session.findWriteCharacteristic() == null && _selected != null) {
      session.writeCharUuid = _selected!.uuid.str;
    }
    if (session.findWriteCharacteristic() == null) {
      _toast(LocaleKeys.dbgSelectCharFirst.tr, error: true);
      return;
    }
    session.inputText = _input.text;
    session.lineEnding = session.lineEnding;
    final ok = await BleManager().sendFromSession(id, recordHistory: true);
    if (!mounted) return;
    if (ok) {
      _toast(LocaleKeys.dbgResendOk.tr);
      return;
    }
    if (_input.text.isNotEmpty) {
      final encoded = BlePayloadCodec.encode(_input.text, session.sendFormat);
      if (encoded == null) {
        _toast(LocaleKeys.dbgEncodeFailed.tr, error: true);
      } else {
        _toast(LocaleKeys.dbgResendFail.tr, error: true);
      }
    }
  }

  /// 启停循环发送（由 [BleManager] 持有定时器）。
  void _toggleLoop() {
    final session = _session;
    final id = _device?.remoteId.str;
    if (session == null || id == null) return;
    session.inputText = _input.text;
    session.loopDelayMs =
        (int.tryParse(_delayCtrl.text.trim()) ?? 10).clamp(1, 60000);
    if (_selected != null) {
      session.writeCharUuid = _selected!.uuid.str;
    }

    final enable = !session.loopSend;
    if (enable) {
      if (session.findWriteCharacteristic() == null) {
        _toast(LocaleKeys.dbgSelectCharFirst.tr, error: true);
        return;
      }
      if (_input.text.trim().isEmpty) {
        _toast(LocaleKeys.dbgAnyChars.tr, error: true);
        return;
      }
    }
    BleManager().setLoopSend(id, enable);
    setState(() {});
  }

  /// 按「显示发送」开关与关键字过滤后的日志。
  List<BleLogEntry> get _filteredLogs {
    final session = _session;
    if (session == null) return const [];
    final q = _filter.text.trim().toLowerCase();
    return session.logs.where((e) {
      if (!session.showSend && e.kind == BleLogKind.tx) return false;
      if (q.isEmpty) return true;
      return e.text.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    // 键盘弹出时不压缩整页（服务列表/日志），只抬升底部发送栏，减少卡顿。
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        // 系统返回 / 左上角返回：仅退出页面，不断开连接。
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Get.back(),
        ),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _deviceName,
              style: const TextStyle(
                fontSize: 18,
                color: Colors.white,
              ),
            ),
            Text(
              _mac,
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _disconnect,
            child: Text(
              LocaleKeys.dbgDisconnect.tr,
              style: const TextStyle(color: Colors.white),
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: Colors.white),
            onSelected: (v) {
              switch (v) {
                case 'files':
                  final device = _device;
                  if (device != null) {
                    Get.toNamed(
                      AppRoutes.bleDebuggerFiles,
                      arguments: device,
                    );
                  }
                case 'export':
                  _exportOrShare(share: false);
                case 'share':
                  _exportOrShare(share: true);
                case 'mtu':
                  _changeMtu();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'files',
                child: Text(LocaleKeys.dbgFsTitle.tr),
              ),
              PopupMenuItem(
                value: 'export',
                child: Text(LocaleKeys.dbgExportLog.tr),
              ),
              PopupMenuItem(
                value: 'share',
                child: Text(LocaleKeys.dbgShareLog.tr),
              ),
              PopupMenuItem(
                value: 'mtu',
                child: Text('${LocaleKeys.dbgModifyMtu.tr} (${_session?.mtu ?? 23})'),
              ),
            ],
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: ColoredBox(
            color: DebuggerTheme.cardBg,
            child: TabBar(
              controller: _tabs,
              labelColor: DebuggerTheme.primary,
              unselectedLabelColor: DebuggerTheme.textSecondary,
              indicatorColor: DebuggerTheme.primary,
              indicator: const UnderlineTabIndicator(
                borderSide: BorderSide(
                  color: DebuggerTheme.primary,
                  width: 3,
                ),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: DebuggerTheme.divider,
              tabs: [
                Tab(text: LocaleKeys.dbgTabBleServices.tr),
                Tab(text: LocaleKeys.dbgTabLiveLog.tr),
              ],
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : Column(
                  children: [
                    Expanded(
                      child: Stack(
                        children: [
                          TabBarView(
                            controller: _tabs,
                            children: [
                              _buildServicesTab(),
                              ListenableBuilder(
                                listenable: _logsListenable ?? _s,
                                builder: (context, _) {
                                  _maybeAutoScrollLogs();
                                  return _buildLogsTab();
                                },
                              ),
                            ],
                          ),
                          // 收起时：可拖动 FAB；拖动不推挤列表。
                          if (!_sendPanelOpen)
                            Positioned.fill(
                              child: DraggableSendFab(
                                label: LocaleKeys.dbgSend.tr,
                                heroTag: 'central_send_fab',
                                initialOffset: _session?.sendFabOffset,
                                onOffsetChanged: (o) {
                                  _session?.sendFabOffset = o;
                                },
                                onPressed: () =>
                                    setState(() => _sendPanelOpen = true),
                              ),
                            ),
                        ],
                      ),
                    ),
                    // 展开时：底部占位推挤内容（一次性），不再叠遮罩。
                    if (_sendPanelOpen)
                      _KeyboardBottomLift(child: _buildSendPanel()),
                  ],
                ),
    );
  }

  /// 「蓝牙服务」页签内容。
  Widget _buildServicesTab() {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 88),
      itemCount: _services.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final s = _services[i];
        final name = BleGattNames.serviceName(s.uuid.str128);
        return Material(
          color: DebuggerTheme.cardBg,
          elevation: 2.5,
          shadowColor: const Color(0x33000000),
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: Theme(
            data: Theme.of(context).copyWith(
              dividerColor: Colors.transparent,
              splashColor: DebuggerTheme.primary.withValues(alpha: 0.08),
              highlightColor: DebuggerTheme.primary.withValues(alpha: 0.04),
            ),
            child: ExpansionTile(
              key: ValueKey('svc_${s.uuid.str128}'),
              initiallyExpanded:
                  (_session?.expandedServiceUuids.contains(s.uuid.str128) ??
                      false),
              onExpansionChanged: (expanded) {
                final session = _session;
                if (session == null) return;
                final uuid = s.uuid.str128;
                if (expanded) {
                  session.expandedServiceUuids.add(uuid);
                } else {
                  session.expandedServiceUuids.remove(uuid);
                }
              },
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: EdgeInsets.zero,
              collapsedIconColor: DebuggerTheme.primary,
              iconColor: DebuggerTheme.primary,
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: DebuggerTheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.bluetooth_searching,
                  size: 20,
                  color: DebuggerTheme.primary,
                ),
              ),
              title: Text(
                name,
                style: const TextStyle(
                  fontSize: 15,
                  color: DebuggerTheme.textPrimary,
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                s.uuid.str128,
                style: const TextStyle(
                  fontSize: 11,
                  color: DebuggerTheme.textSecondary,
                ),
              ),
              children: [
                for (var j = 0; j < s.characteristics.length; j++) ...[
                  if (j == 0)
                    const Divider(height: 1, color: DebuggerTheme.divider),
                  _charTile(s.characteristics[j]),
                  if (j < s.characteristics.length - 1)
                    const Divider(
                      height: 1,
                      indent: 12,
                      endIndent: 12,
                      color: DebuggerTheme.divider,
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// 单个特征行：读 / Notify / 选中写入。
  Widget _charTile(BluetoothCharacteristic c) {
    final p = c.properties;
    final id = BleManager().charKeyOf(c);
    final notifying = _notifyingIds.contains(id);
    final reading = _readingIds.contains(id);
    final readValue = _lastReadValues[id];
    final selected = _selected?.uuid == c.uuid &&
        _selected?.remoteId == c.remoteId &&
        _selected?.serviceUuid == c.serviceUuid;
    final props = <String>[];
    if (p.indicate) props.add('INDICATE');
    if (p.notify) props.add('NOTIFY');
    if (p.read) props.add('READ');
    if (p.write) props.add('WRITE');
    if (p.writeWithoutResponse) props.add('WRITE NR');

    const inactive = DebuggerTheme.iconMuted;
    const active = DebuggerTheme.primary;

    return Material(
      color: selected ? const Color(0xFFE3F2FD) : DebuggerTheme.cardBg,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    BleGattNames.characteristicName(c.uuid.str128),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: DebuggerTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    c.uuid.str128,
                    style: const TextStyle(
                      fontSize: 11,
                      color: DebuggerTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${LocaleKeys.dbgProperties.tr}: ${props.join(', ')}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: DebuggerTheme.textSecondary,
                    ),
                  ),
                  if (readValue != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${LocaleKeys.dbgValue.tr}: $readValue',
                      style: const TextStyle(
                        fontSize: 12,
                        color: DebuggerTheme.textPrimary,
                        height: 1.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (p.notify || p.indicate)
                  IconButton(
                    tooltip: notifying
                        ? LocaleKeys.dbgNotifyOff.tr
                        : LocaleKeys.dbgNotifyOn.tr,
                    onPressed: () => _toggleNotify(c),
                    icon: Icon(
                      notifying
                          ? Icons.notifications_rounded
                          : Icons.notifications_none_rounded,
                      size: 26,
                      color: notifying ? active : inactive,
                    ),
                  ),
                if (p.read)
                  IconButton(
                    tooltip: LocaleKeys.dbgRead.tr,
                    onPressed: reading ? null : () => _readChar(c),
                    icon: reading
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.download_rounded,
                            size: 26,
                            color: inactive,
                          ),
                  ),
                if (p.write || p.writeWithoutResponse)
                  IconButton(
                    tooltip: LocaleKeys.dbgWrite.tr,
                    onPressed: () => _selectForWrite(c),
                    icon: Icon(
                      Icons.upload_rounded,
                      size: 26,
                      color: selected ? active : inactive,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 「实时日志」页签内容。
  Widget _buildLogsTab() {
    final logs = _filteredLogs;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Column(
            children: [
              TextField(
                controller: _filter,
                decoration: InputDecoration(
                  hintText: LocaleKeys.dbgFilterHint.tr,
                  isDense: true,
                  border: const OutlineInputBorder(),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                onChanged: (_) => _filterRevision.value++,
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    Text(
                      '${LocaleKeys.dbgDisplayFormat.tr}: ',
                      style: const TextStyle(fontSize: 12),
                    ),
                    DropdownButton<BlePayloadFormat>(
                      value: _s.displayFormat,
                      underline: const SizedBox.shrink(),
                      items: [
                        for (final f in BlePayloadFormat.values)
                          DropdownMenuItem(
                            value: f,
                            child: Text(BlePayloadCodec.formatLabel(f)),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) _saveDisplayFormat(v);
                      },
                    ),
                    const SizedBox(width: 8),
                    _check(
                      LocaleKeys.dbgShowSend.tr,
                      _s.showSend,
                      (v) {
                        _s.showSend = v;
                        _s.touch();
                      },
                    ),
                    _check(
                      LocaleKeys.dbgAutoScroll.tr,
                      _s.autoScroll,
                      (v) {
                        _s.autoScroll = v;
                        _s.touch();
                      },
                    ),
                    _check(
                      LocaleKeys.dbgSimplify.tr,
                      _s.simplify,
                      (v) {
                        _s.simplify = v;
                        _s.touch();
                      },
                    ),
                  ],
                ),
              ),
              Row(
                children: [
                  IconButton(
                    onPressed: () => _s.setPaused(!_s.paused),
                    icon: Icon(_s.paused ? Icons.play_arrow : Icons.pause),
                    color: DebuggerTheme.primary,
                  ),
                  IconButton(
                    onPressed: () => _s.clearLogs(),
                    icon: const Icon(Icons.delete_outline),
                    color: DebuggerTheme.primary,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: LocaleKeys.dbgRxStats.trParams({
                                  'p': '${_s.rxPackets}',
                                  'b': '${_s.rxBytes}',
                                }),
                                style: const TextStyle(
                                  color: Color(0xFF2E7D32),
                                  fontSize: 11,
                                ),
                              ),
                              const TextSpan(text: '  '),
                              TextSpan(
                                text: LocaleKeys.dbgTxStats.trParams({
                                  'okp': '${_s.txOkPackets}',
                                  'okb': '${_s.txOkBytes}',
                                  'fp': '${_s.txFailPackets}',
                                  'fb': '${_s.txFailBytes}',
                                }),
                                style: const TextStyle(
                                  color: DebuggerTheme.primary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          LocaleKeys.dbgRxRate5s.trParams({
                            'rx': _s.rxPerSecondHistory.join(', '),
                            'tx': _s.txPerSecondHistory.join(', '),
                          }),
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
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: logs.isEmpty
              ? Center(child: Text(LocaleKeys.dbgIoLogEmpty.tr))
              : ListView.builder(
                  controller: _logScroll,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                  itemCount: logs.length,
                  itemBuilder: (_, i) {
                    final e = logs[i];
                    final color = switch (e.kind) {
                      BleLogKind.tx => DebuggerTheme.primary,
                      BleLogKind.rx => const Color(0xFF2E7D32),
                      BleLogKind.sys => DebuggerTheme.textPrimary,
                    };
                    final line = _s.simplify ? e.text : '${e.ts}> ${e.text}';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        line,
                        softWrap: true,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: color,
                          fontFamily: 'monospace',
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// 日志工具栏复选框。
  Widget _check(String label, bool value, ValueChanged<bool> onChanged) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 28,
          height: 28,
          child: Checkbox(
            value: value,
            onChanged: (v) => onChanged(v ?? false),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        Text(label, style: const TextStyle(fontSize: 11)),
        const SizedBox(width: 4),
      ],
    );
  }

  /// 悬浮发送面板（编码、写入模式、输入、循环发送）。
  Widget _buildSendPanel() {
    final session = _session;
    if (session == null) return const SizedBox.shrink();
    return Material(
      elevation: 12,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      color: Colors.white,
      // 底部安全区由外层按键盘/导航栏高度统一处理，避免重复留白。
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(Icons.upload, color: DebuggerTheme.primary, size: 20),
                const SizedBox(width: 6),
                Text(
                  LocaleKeys.dbgSend.tr,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () async {
                    final id = _device?.remoteId.str;
                    if (id == null) return;
                    await Get.toNamed(
                      AppRoutes.bleDebuggerSendHistory,
                      arguments: id,
                    );
                    if (!mounted) return;
                    final s = _session;
                    if (s != null) {
                      _input.text = s.inputText;
                      setState(() {});
                    }
                  },
                  icon: const Icon(Icons.history, size: 18),
                  label: Text(LocaleKeys.dbgSendHistory.tr),
                ),
                IconButton(
                  tooltip: LocaleKeys.dbgCollapse.tr,
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    setState(() => _sendPanelOpen = false);
                  },
                  icon: const Icon(Icons.keyboard_arrow_down),
                  color: DebuggerTheme.primary,
                ),
              ],
            ),
            Row(
              children: [
                Text(
                  '${LocaleKeys.dbgDataFormat.tr}: ',
                  style: const TextStyle(fontSize: 13),
                ),
                Expanded(
                  child: TextField(
                    controller: _input,
                    decoration: InputDecoration(
                      hintText: session.sendFormat == BlePayloadFormat.hex
                          ? '11 22 AB'
                          : LocaleKeys.dbgAnyChars.tr,
                      isDense: true,
                      border: const UnderlineInputBorder(),
                    ),
                    onChanged: _onSendInputChanged,
                  ),
                ),
                const SizedBox(width: 8),
                ListenableBuilder(
                  listenable: _input,
                  builder: (context, _) {
                    final canSend =
                        (_selected != null || session.writeCharUuid != null) &&
                            _input.text.isNotEmpty;
                    return FilledButton(
                      onPressed: canSend ? _sendOnce : null,
                      style: FilledButton.styleFrom(
                        backgroundColor: DebuggerTheme.primary,
                        disabledBackgroundColor: Colors.grey.shade300,
                        minimumSize: const Size(64, 36),
                      ),
                      child: Text(LocaleKeys.dbgSend.tr),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text(
                    '${LocaleKeys.dbgSendFormat.tr}: ',
                    style: const TextStyle(fontSize: 12),
                  ),
                  DropdownButton<BlePayloadFormat>(
                    value: session.sendFormat,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final f in BlePayloadFormat.values)
                        DropdownMenuItem(
                          value: f,
                          child: Text(
                            f == BlePayloadFormat.ascii
                                ? 'us-ascii'
                                : BlePayloadCodec.formatLabel(f),
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) _saveSendFormat(v);
                    },
                  ),
                  const SizedBox(width: 8),
                  _modeChip(BleWriteMode.withResponse, 'Default'),
                  _modeChip(BleWriteMode.withoutResponse, 'No Response'),
                  _modeChip(BleWriteMode.signed, 'Signed'),
                ],
              ),
            ),
            Row(
              children: [
                SizedBox(
                  width: 28,
                  height: 28,
                  child: Checkbox(
                    value: session.loopSend,
                    onChanged: (v) {
                      if (v == null) return;
                      if (v == session.loopSend) return;
                      _toggleLoop();
                    },
                  ),
                ),
                GestureDetector(
                  onTap: _toggleLoop,
                  behavior: HitTestBehavior.opaque,
                  child: Text(
                    LocaleKeys.dbgLoopSend.tr,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(width: 12),
                Text(LocaleKeys.dbgDelayMs.tr,
                    style: const TextStyle(fontSize: 13)),
                SizedBox(
                  width: 56,
                  child: TextField(
                    controller: _delayCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 6),
                    ),
                    onChanged: (v) {
                      session.loopDelayMs =
                          (int.tryParse(v.trim()) ?? 10).clamp(1, 60000);
                    },
                  ),
                ),
              ],
            ),
            if (_selected != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${LocaleKeys.dbgWriteTarget.tr}: ${_selected!.uuid.str128}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: DebuggerTheme.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 写入模式选择芯片。
  Widget _modeChip(BleWriteMode mode, String label) {
    final selected = _s.writeMode == mode;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 11)),
        selected: selected,
        visualDensity: VisualDensity.compact,
        onSelected: (_) => _saveWriteMode(mode),
      ),
    );
  }

  /// 编码格式 → KV 键。
  static String _formatToKey(BlePayloadFormat f) => switch (f) {
        BlePayloadFormat.hex => 'hex',
        BlePayloadFormat.ascii => 'ascii',
        BlePayloadFormat.utf8 => 'utf8',
        BlePayloadFormat.gbk => 'gbk',
      };

  /// KV 键 → 编码格式。
  static BlePayloadFormat? _formatFromKey(String? key) => switch (key) {
        'hex' => BlePayloadFormat.hex,
        'ascii' => BlePayloadFormat.ascii,
        'utf8' => BlePayloadFormat.utf8,
        'gbk' => BlePayloadFormat.gbk,
        _ => null,
      };

  /// 写入模式 → KV 键。
  static String _writeModeToKey(BleWriteMode m) => switch (m) {
        BleWriteMode.withResponse => 'default',
        BleWriteMode.withoutResponse => 'no_rsp',
        BleWriteMode.signed => 'signed',
      };

  /// KV 键 → 写入模式。
  static BleWriteMode? _writeModeFromKey(String? key) => switch (key) {
        'default' => BleWriteMode.withResponse,
        'no_rsp' => BleWriteMode.withoutResponse,
        'signed' => BleWriteMode.signed,
        _ => null,
      };
}

/// 按键盘 / 系统导航栏高度抬升子组件；自身订阅 viewInsets，避免整页重建。
class _KeyboardBottomLift extends StatelessWidget {
  /// 创建键盘抬升包装。
  const _KeyboardBottomLift({required this.child});

  /// 被抬升的子组件（通常为发送面板）。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final safe = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard > 0 ? keyboard : safe),
      child: child,
    );
  }
}

/// MTU 输入对话框：自行持有并释放 [TextEditingController]，避免关闭时断言崩溃。
class _MtuInputDialog extends StatefulWidget {
  /// 创建 MTU 对话框。
  const _MtuInputDialog({
    required this.initial,
    this.currentNegotiated,
  });

  /// 初始偏好 MTU。
  final int initial;

  /// 当前已协商到的 MTU（仅展示）。
  final int? currentNegotiated;

  @override
  State<_MtuInputDialog> createState() => _MtuInputDialogState();
}

/// [_MtuInputDialog] 的状态。
class _MtuInputDialogState extends State<_MtuInputDialog> {
  /// MTU 数字输入控制器。
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: '${widget.initial}');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final negotiated = widget.currentNegotiated;
    return AlertDialog(
      title: Text(LocaleKeys.dbgModifyMtu.tr),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (negotiated != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                LocaleKeys.dbgMtuNegotiatedHint.trParams({
                  'mtu': '$negotiated',
                }),
                style: const TextStyle(fontSize: 13, color: Colors.black54),
              ),
            ),
          TextField(
            controller: _ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: LocaleKeys.dbgMtuRequestLabel.tr,
            ),
            onSubmitted: (_) => _confirm(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(LocaleKeys.cancel.tr),
        ),
        FilledButton(
          onPressed: _confirm,
          child: Text(LocaleKeys.confirm.tr),
        ),
      ],
    );
  }

  /// 校验并返回用户输入的 MTU。
  void _confirm() {
    final v = int.tryParse(_ctrl.text.trim());
    if (v == null) return;
    Navigator.pop(context, v.clamp(23, 517));
  }
}
