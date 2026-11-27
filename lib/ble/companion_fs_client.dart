import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:sifli_companion/ble/companion_fs_proto.dart';
import 'package:sifli_companion/log/app_log.dart';

/// 单个外设的最小 Companion FS（BLE MTP）客户端。
///
/// 覆盖协议参考实现（ESP32 `ble_transfer`）的全部文件命令：
/// LIST / STAT / READ / WRITE_OPEN / WRITE_DATA / WRITE_CLOSE /
/// DELETE / MKDIR / RENAME。
///
/// 关键约束：
/// - 0xFF15 / 0xFF16 是单通道：同一时刻只允许一个事务，[list]/[readTo]/
///   [upload] 等全部经 [_serial] 串行排队；
/// - 设备只通过 0xFF16 notify 回复，因此必须先订上 CCCD；首帧 3 s 无响应时
///   补写一次 CCCD，整条命令 20 s 超时；
/// - READ 由设备连续 notify 多帧（每帧等 notify 完成才发下一帧），App 按
///   `seq` 连续性与 LAST 收尾；
/// - WRITE_DATA 无响应：默认 WRITE_NO_RSP 连续发，每 16 帧改用一次带响应写
///   （信用位，避免 Android GATT 队列溢出），最后一帧强制带响应；
/// - 设备要求加密链路：未配对时写入会失败，由调用方引导配对。
///
/// 除文件通道外，本客户端还负责同一连接上的 0xFF12 状态订阅：
/// `prepare()` 发现 0xFF11（协议版本）与 0xFF12（设备状态）特征，读取一次
/// 初始值并订阅 Notify；状态通过 [statusListenable] 推给界面。断连后
/// [reset] 会清除订阅，下一次 `prepare()` 自动重新订阅，全程不新建 GATT 连接。
class CompanionFsClient {
  CompanionFsClient._(this.device) {
    _connStateSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        unawaited(reset());
      }
    });
  }

  /// 按 remoteId 复用客户端（同一设备可能同时有「文件 Tab」和推送页两个实例）。
  static final Map<String, CompanionFsClient> _pool = {};

  /// 获取（或创建）某设备的共享客户端，并增加引用计数。
  static CompanionFsClient acquire(BluetoothDevice device) {
    final key = device.remoteId.str;
    final client = _pool.putIfAbsent(key, () => CompanionFsClient._(device));
    client._refs++;
    return client;
  }

  /// 释放引用；最后一个引用释放时退订并移出池。
  static void release(CompanionFsClient client) {
    client._refs--;
    if (client._refs > 0) return;
    _pool.remove(client.device.remoteId.str);
    unawaited(client.dispose());
  }

  /// 目标设备。
  final BluetoothDevice device;

  int _refs = 0;

  BluetoothCharacteristic? _cmdChar;
  BluetoothCharacteristic? _dataChar;
  StreamSubscription<List<int>>? _dataSub;

  BluetoothCharacteristic? _versionChar;
  BluetoothCharacteristic? _statusChar;
  StreamSubscription<List<int>>? _statusSub;
  StreamSubscription<BluetoothConnectionState>? _connStateSub;

  final ValueNotifier<CompanionStatusSnapshot> _statusSnapshot =
      ValueNotifier<CompanionStatusSnapshot>(CompanionStatusSnapshot.empty);
  int? _protoVersion;
  CompanionDeviceStatus? _status;
  Uint8List? _statusRaw;
  int _notifyCount = 0;
  DateTime? _lastNotifyAt;
  bool _statusSubscribed = false;
  bool _disposed = false;

  bool _ready = false;
  bool _subscribed = false;
  int _mtu = 23;
  int _tid = 0;

  /// 串行锁：上一条事务的 gate。
  Future<void> _lock = Future<void>.value();

  Completer<Uint8List>? _wait;
  int _waitTid = -1;
  int _waitCmd = -1;
  int _expectSeq = 0;
  int _lastTid = 0;
  final List<List<int>> _chunks = [];

  /// 上传期间设备主动报的 WRITE_DATA 错误（无响应，只能异步记录）。
  CompanionFsException? _writeError;

  Timer? _firstFrameTimer;
  bool _cccdRetried = false;

  /// 协商后的 ATT MTU。
  int get mtu => _mtu;

  /// 是否已发现服务并订上通知。
  bool get isReady => _ready && _subscribed && device.isConnected;

  /// 单帧可携带的最大 payload：`mtu - 3 - 8`，且不超过固件 512 帧上限。
  int get maxDataPayload {
    final att = _mtu - 3 - CompanionFs.dataHeaderLen;
    return math.max(1, math.min(att, CompanionFs.maxFramePayload));
  }

  /// 单次 READ 命令拉取的字节数（多帧 notify，减少往返）。
  int get readBurst => math.min(16384, maxDataPayload * 32);

  /// 0xFF11 / 0xFF12 的实时快照（页面用 [ValueListenableBuilder] 或监听）。
  ValueListenable<CompanionStatusSnapshot> get statusListenable =>
      _statusSnapshot;

  /// 当前快照；未收到状态时 [CompanionStatusSnapshot.empty]。
  CompanionStatusSnapshot get statusSnapshot => _statusSnapshot.value;

  /// 0xFF12 通知累计计数（跨重连保留）。
  int get notifyCount => _notifyCount;

  /// 发现 0xFF10 / 0xFF15 / 0xFF16 / 0xFF12，订阅两个 Notify 并协商 MTU。
  Future<void> prepare() => _serial(_prepareLocked);

  /// 列目录（设备内部按页流式返回，无需游标）。
  Future<List<CompanionFsEntry>> list(String path) => _serial(() async {
    await _prepareLocked();
    return _listLocked(path);
  });

  /// 一次原子探测：LIST `/` + STAT 当前大小 + 按该大小 READ `path`。
  ///
  /// 三步在同一个串行事务内完成，中间不会插入手动上传/下载。文件大小以
  /// 设备当轮 STAT 为准（`/settings/run` 会随设备运行变化）；READ 出现短读时
  /// 自动从新 offset 续读，短读次数通过 [CompanionFsProbe.retries] 返回。
  Future<CompanionFsProbe> probeListAndRead(String path) => _serial(() async {
    await _prepareLocked();
    final stopwatch = Stopwatch()..start();
    final root = await _listLocked('');
    final stat = await _statLocked(path);
    if (stat.type != CompanionFs.entryFile) {
      throw const CompanionFsException('探测目标不是普通文件', status: 21);
    }
    final read = await _readAllLocked(path, stat.size);
    stopwatch.stop();
    return CompanionFsProbe(
      rootEntries: root,
      size: stat.size,
      data: read.data,
      crc: CompanionFs.crc32Part(read.data),
      retries: read.retries,
      elapsed: stopwatch.elapsed,
    );
  });

  /// 查询路径元数据。
  Future<CompanionFsEntry> stat(String path) => _serial(() async {
    await _prepareLocked();
    return _statLocked(path);
  });

  /// 查询路径元数据（已在 [_serial] 内）。
  Future<CompanionFsEntry> _statLocked(String path) async {
    final body = await _commandLocked(
      CompanionFs.stat,
      CompanionFs.pathBytes(path),
    );
    if (body.length < 9) {
      throw const CompanionFsException('STAT 回复过短');
    }
    final name = CompanionFs.wirePath(path).split('/').last;
    return CompanionFsEntry(
      type: body[0],
      size: CompanionFs.readU32(body, 1),
      mtime: CompanionFs.readU32(body, 5),
      name: name,
    );
  }

  /// 列目录（已在 [_serial] 内）。
  Future<List<CompanionFsEntry>> _listLocked(String path) async {
    final pathBytes = CompanionFs.pathBytes(path);
    final payload = Uint8List(2 + pathBytes.length);
    payload.setRange(0, 2, CompanionFs.u16(0));
    payload.setRange(2, payload.length, pathBytes);
    final body = await _commandLocked(CompanionFs.list, payload);
    return CompanionFsEntry.parseList(body);
  }

  /// 从 [offset] 起按 [total] 读取整文件。
  ///
  /// 设备偶发把 READ 少回 1 字节（`READ end left=1`）：此处按已收长度从新
  /// offset 续读，直到收满 [total]；每次短读计入 [CompanionFsProbe.retries]。
  Future<({Uint8List data, int retries})> _readAllLocked(
    String path,
    int total,
  ) async {
    if (total < 0) {
      throw const CompanionFsException('READ 长度无效');
    }
    final data = Uint8List(total);
    var done = 0;
    var retries = 0;
    while (done < total) {
      final want = math.min(total - done, readBurst);
      final body = await _readChunkLocked(path, done, want);
      if (body.isEmpty) {
        throw CompanionFsException('READ 返回空数据（$done/$total）', partial: body);
      }
      if (body.length > want) {
        throw CompanionFsException(
          'READ 返回 ${body.length} 字节，超过请求 $want',
          partial: body,
        );
      }
      data.setRange(done, done + body.length, body);
      done += body.length;
      if (body.length < want) retries++;
    }
    return (data: data, retries: retries);
  }

  /// 单条 READ：从 [offset] 起读 [total] 字节（多帧回复由 [_commandLocked] 拼接）。
  Future<Uint8List> _readChunkLocked(String path, int offset, int total) async {
    final pathBytes = CompanionFs.pathBytes(path);
    final payload = Uint8List(9 + pathBytes.length);
    payload.setRange(0, 4, CompanionFs.u32(offset));
    payload.setRange(4, 8, CompanionFs.u32(total));
    payload[8] = 0;
    payload.setRange(9, payload.length, pathBytes);
    return _commandLocked(CompanionFs.read, payload);
  }

  /// 从 [offset] 起读取 [total] 字节，按 burst 分多轮 READ。
  ///
  /// [onChunk] 收到每批数据（已按 seq 校验），[done] 为累计已读字节。
  /// 收到空帧或不足时抛异常；调用方负责文件落盘。
  Future<void> readTo(
    String path, {
    required int total,
    int offset = 0,
    required FutureOr<void> Function(Uint8List chunk, int done) onChunk,
    void Function(int done, int total)? onProgress,
  }) => _serial(() async {
    await _prepareLocked();
    if (total < 0) {
      throw const CompanionFsException('READ 长度无效');
    }
    final pathBytes = CompanionFs.pathBytes(path);
    var done = offset;
    onProgress?.call(done, total);
    while (done < total) {
      final want = math.min(total - done, readBurst);
      final payload = Uint8List(9 + pathBytes.length);
      payload.setRange(0, 4, CompanionFs.u32(done));
      payload.setRange(4, 8, CompanionFs.u32(want));
      payload[8] = 0;
      payload.setRange(9, payload.length, pathBytes);
      final body = await _commandLocked(CompanionFs.read, payload);
      if (body.isEmpty) {
        throw CompanionFsException('READ 返回空数据（$done/$total）', partial: body);
      }
      if (body.length > want) {
        throw CompanionFsException('READ 返回 ${body.length} 字节，超过请求 $want');
      }
      done += body.length;
      await onChunk(body, done);
      onProgress?.call(done, total);
    }
  });

  /// 上传整个文件（[data] 为全量内容）。
  ///
  /// [resume] 为 true 时先按 WRITE_OPEN 返回的 offset/crc 校验设备侧 `.part`，
  /// 一致则从该 offset 继续；不一致自动从头上传。整文件 CRC32 由 WRITE_CLOSE
  /// 提交校验。
  Future<void> upload(
    String path,
    List<int> data, {
    bool resume = true,
    void Function(int done, int total)? onProgress,
  }) => _serial(() async {
    await _prepareLocked();
    final crcAll = CompanionFs.crc32Part(data);
    // 上一次事务可能残留迟到的 WRITE_DATA 错误帧，先清掉避免误判本次失败。
    _writeError = null;
    try {
      await _uploadOnce(
        path,
        data,
        crcAll: crcAll,
        resume: resume,
        onProgress: onProgress,
      );
    } on CompanionFsException catch (e) {
      // 仅「设备 .part 前缀不符」才整文件重传；设备侧 EIO（errno 5）多为链路
      // 丢帧，整文件重发只会再失败一次，交给界面提示「重试」按 .part 续传。
      final retryable = resume && e.retryFromStart;
      if (!retryable) rethrow;
      await AppLog.w(_tag, '续传前缀不符（$e），改为从头上传');
      await _uploadOnce(
        path,
        data,
        crcAll: crcAll,
        resume: false,
        onProgress: onProgress,
      );
    }
  });

  /// 删除文件或空目录（设备侧同时清理 `.part`）。
  Future<void> delete(String path) => _serial(() async {
    await _prepareLocked();
    await _commandLocked(CompanionFs.delete, CompanionFs.pathBytes(path));
  });

  /// 创建目录。
  Future<void> mkdir(String path) => _serial(() async {
    await _prepareLocked();
    await _commandLocked(CompanionFs.mkdir, CompanionFs.pathBytes(path));
  });

  /// 重命名 / 移动（设备侧同时改名 `.part`）。
  Future<void> rename(String from, String to) => _serial(() async {
    await _prepareLocked();
    final fromBytes = CompanionFs.pathBytes(from);
    final toBytes = CompanionFs.pathBytes(to);
    if (fromBytes.length > 255) {
      throw const CompanionFsException('源路径超过 255 字节');
    }
    final payload = Uint8List(1 + fromBytes.length + toBytes.length);
    payload[0] = fromBytes.length;
    payload.setRange(1, 1 + fromBytes.length, fromBytes);
    payload.setRange(1 + fromBytes.length, payload.length, toBytes);
    await _commandLocked(CompanionFs.rename, payload);
  });

  /// 连接断开 / 主动停用时复位通道（未完成的事务以错误结束）。
  Future<void> reset() async {
    final wait = _wait;
    _clearWait();
    if (wait != null && !wait.isCompleted) {
      wait.completeError(
        const CompanionFsUnavailableException('连接已断开，文件事务已中止'),
      );
    }
    await _dataSub?.cancel();
    _dataSub = null;
    await _statusSub?.cancel();
    _statusSub = null;
    _statusSubscribed = false;
    _cmdChar = null;
    _dataChar = null;
    _statusChar = null;
    _versionChar = null;
    _ready = false;
    _subscribed = false;
    _writeError = null;
    _publishStatus();
  }

  /// 退订并释放。
  Future<void> dispose() async {
    _disposed = true;
    await reset();
    await _connStateSub?.cancel();
    _connStateSub = null;
    _firstFrameTimer?.cancel();
    _firstFrameTimer = null;
    _statusSnapshot.dispose();
  }

  static const String _tag = 'CompanionFs';

  /// 串行执行：同一时刻只跑一个 FS 事务。
  Future<T> _serial<T>(Future<T> Function() body) {
    final previous = _lock;
    final gate = Completer<void>();
    _lock = gate.future;
    return () async {
      try {
        await previous;
      } catch (_) {
        // 上一条事务失败不影响后续排队。
      }
      try {
        return await body();
      } finally {
        gate.complete();
      }
    }();
  }

  /// 发现服务 + 订阅 notify + 协商 MTU（已在 [_serial] 内）。
  Future<void> _prepareLocked() async {
    if (_ready && _subscribed && _cmdChar != null && _dataChar != null) {
      if (!device.isConnected) {
        throw const CompanionFsUnavailableException('设备未连接');
      }
      // 0xFF12 订阅失败过而文件通道仍可用：下次操作时补订一次。
      if (_statusChar != null && !_statusSubscribed) {
        await _subscribeStatusLocked();
      }
      return;
    }
    _ready = false;
    _subscribed = false;
    if (!device.isConnected) {
      throw const CompanionFsUnavailableException('设备未连接');
    }

    final List<BluetoothService> services;
    try {
      services = await device.discoverServices();
    } catch (e) {
      throw CompanionFsUnavailableException('发现 GATT 服务失败：$e');
    }

    BluetoothService? fsService;
    for (final service in services) {
      if (service.uuid ==
          Guid(CompanionFs.serviceUuid.toRadixString(16).padLeft(4, '0'))) {
        fsService = service;
        break;
      }
    }
    if (fsService == null) {
      throw const CompanionFsUnavailableException(
        '设备未提供 0xFF10 文件服务（固件可能未启用 BLE 文件传输）',
      );
    }

    _cmdChar = _findChar(fsService, CompanionFs.commandUuid);
    _dataChar = _findChar(fsService, CompanionFs.dataUuid);
    _versionChar = _findChar(fsService, CompanionFs.protoVersionUuid);
    _statusChar = _findChar(fsService, CompanionFs.statusUuid);
    final cmd = _cmdChar;
    final data = _dataChar;
    if (cmd == null) {
      throw const CompanionFsUnavailableException('0xFF10 服务缺少 0xFF15 命令特征');
    }
    if (data == null) {
      throw const CompanionFsUnavailableException('0xFF10 服务缺少 0xFF16 数据特征');
    }
    final props = cmd.properties;
    if (!props.write && !props.writeWithoutResponse) {
      throw const CompanionFsUnavailableException('0xFF15 不可写');
    }
    if (!data.properties.notify && !data.properties.indicate) {
      throw const CompanionFsUnavailableException('0xFF16 不支持 Notify');
    }

    await _subscribeLocked();
    await _negotiateMtuLocked();
    await _subscribeStatusLocked();
    await _readStatusLocked();
    _ready = true;
    await AppLog.i(
      _tag,
      'FS 就绪 ${device.remoteId.str} mtu=$_mtu chunk=$maxDataPayload '
      'enc=${data.properties.notifyEncryptionRequired} '
      'status_sub=$_statusSubscribed proto=${_protoVersion == null ? '-' : '0x${_protoVersion!.toRadixString(16).padLeft(4, '0')}'}',
    );
  }

  /// 订阅 0xFF16：先挂监听再写 CCCD，双写一次规避 Android 133/缓存。
  Future<void> _subscribeLocked() async {
    final char = _dataChar!;
    await _dataSub?.cancel();
    _dataSub = char.onValueReceived.listen(_onFrame);
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await char.setNotifyValue(true);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await char.setNotifyValue(true);
        _subscribed = true;
        return;
      } catch (e) {
        lastError = e;
        await AppLog.w(_tag, '订阅 0xFF16 失败（第 ${attempt + 1}/3 次）：$e');
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    throw CompanionFsUnavailableException(
      '0xFF16 通知订阅失败${lastError == null ? '' : '：$lastError'}',
    );
  }

  /// 订阅 0xFF12 设备状态（失败只记录，不影响文件通道）。
  Future<void> _subscribeStatusLocked() async {
    final char = _statusChar;
    _statusSubscribed = false;
    if (char == null) {
      await AppLog.w(_tag, '设备未提供 0xFF12 状态特征，跳过状态订阅');
      _publishStatus();
      return;
    }
    if (!char.properties.notify && !char.properties.indicate) {
      await AppLog.w(_tag, '0xFF12 不支持 Notify，状态卡片只能显示 Read 值');
      _publishStatus();
      return;
    }
    await _statusSub?.cancel();
    _statusSub = char.onValueReceived.listen(_onStatusValue);
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await char.setNotifyValue(true);
        _statusSubscribed = true;
        await AppLog.i(_tag, '0xFF12 状态订阅成功');
        _publishStatus();
        return;
      } catch (e) {
        lastError = e;
        await AppLog.w(_tag, '订阅 0xFF12 失败（第 ${attempt + 1}/2 次）：$e');
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    _publishStatus();
    await AppLog.w(_tag, '0xFF12 状态订阅失败：$lastError');
  }

  /// 读一次 0xFF11 协议版本与 0xFF12 初始状态（失败不阻塞文件通道）。
  Future<void> _readStatusLocked() async {
    final versionChar = _versionChar;
    if (versionChar != null) {
      try {
        final data = await versionChar.read().timeout(
          const Duration(seconds: 3),
        );
        if (data.length >= 2) {
          _protoVersion = CompanionFs.readU16(data);
          await AppLog.i(
            _tag,
            '0xFF11 协议版本 0x${_protoVersion!.toRadixString(16).padLeft(4, '0')}',
          );
        }
      } catch (e) {
        await AppLog.i(_tag, '读 0xFF11 协议版本失败：$e');
      }
    }
    final statusChar = _statusChar;
    if (statusChar != null) {
      try {
        final data = await statusChar.read().timeout(
          const Duration(seconds: 4),
        );
        if (data.isNotEmpty) {
          _onStatusValue(data, fromNotify: false);
        }
      } catch (e) {
        await AppLog.i(_tag, '读 0xFF12 初始状态失败：$e');
      }
    }
    _publishStatus();
  }

  /// 处理 0xFF12 Notify / Read 值：解析可识别字段并累计 notify 计数。
  void _onStatusValue(List<int> data, {bool fromNotify = true}) {
    final raw = Uint8List.fromList(data);
    _statusRaw = raw;
    _status = CompanionDeviceStatus.tryParse(raw);
    if (fromNotify) {
      _notifyCount++;
      _lastNotifyAt = DateTime.now();
    }
    _publishStatus();
    if (!fromNotify) {
      unawaited(
        AppLog.i(
          _tag,
          'FF12 读取 ${raw.length} B ${_hex(raw)} '
          'mesh_seq=${_status?.meshSeq ?? '-'}',
        ),
      );
      return;
    }
    // 板端 5 s 心跳：每 12 条（约 1 min）记一行，避免刷爆日志。
    if (_notifyCount == 1 || _notifyCount % 12 == 0) {
      unawaited(
        AppLog.i(
          _tag,
          'FF12 notify #$_notifyCount len=${raw.length} ${_hex(raw)}',
        ),
      );
    }
  }

  /// 发布快照；dispose 后不再触发。
  void _publishStatus() {
    if (_disposed) return;
    _statusSnapshot.value = CompanionStatusSnapshot(
      protoVersion: _protoVersion,
      status: _status,
      raw: _statusRaw,
      notifyCount: _notifyCount,
      lastNotifyAt: _lastNotifyAt,
      subscribed: _statusSubscribed,
    );
  }

  /// 小写连续 hex。
  static String _hex(List<int> data) =>
      data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// 请求 MTU 247；失败则沿用当前值。
  Future<void> _negotiateMtuLocked() async {
    final current = device.mtuNow;
    _mtu = current > 0 ? current : 23;
    if (_mtu == CompanionFs.desiredMtu) return;
    try {
      final negotiated = await device.requestMtu(
        CompanionFs.desiredMtu,
        predelay: 0.15,
      );
      if (negotiated > 0) _mtu = negotiated;
      await AppLog.i(_tag, 'MTU 请求 ${CompanionFs.desiredMtu} → $_mtu');
    } catch (e) {
      _mtu = device.mtuNow;
      await AppLog.w(_tag, 'MTU 协商失败，沿用 $_mtu：$e');
    }
  }

  /// 在服务内查特征（支持 16 位短 UUID）。
  BluetoothCharacteristic? _findChar(BluetoothService service, int shortUuid) {
    final uuid = Guid(shortUuid.toRadixString(16).padLeft(4, '0'));
    for (final characteristic in service.characteristics) {
      if (characteristic.uuid == uuid) return characteristic;
    }
    return null;
  }

  /// 发送一条命令并等待对应 tid/cmd 的多帧回复，返回拼接后的 payload。
  Future<Uint8List> _commandLocked(int cmd, List<int> payload) async {
    final cmdChar = _cmdChar;
    if (cmdChar == null || _dataChar == null || !_subscribed) {
      throw const CompanionFsUnavailableException('FS 通道未就绪');
    }
    if (_wait != null) {
      throw StateError('FS 事务未串行化（内部错误）');
    }

    final tid = _nextTid();
    final frame = Uint8List(CompanionFs.commandHeaderLen + payload.length);
    frame[0] = cmd;
    frame[1] = tid;
    frame.setRange(CompanionFs.commandHeaderLen, frame.length, payload);

    _chunks.clear();
    _expectSeq = 0;
    _cccdRetried = false;
    final wait = Completer<Uint8List>();
    _wait = wait;
    _waitTid = tid;
    _waitCmd = cmd;
    _lastTid = tid;

    // 首帧看门狗：3 s 没有任何 FS Data 时轻量补写一次 CCCD（不拆监听）。
    _firstFrameTimer = Timer(CompanionFs.firstFrameTimeout, () {
      if (wait.isCompleted || _chunks.isNotEmpty) return;
      unawaited(_retryCccd());
    });

    try {
      await cmdChar.write(frame, withoutResponse: !cmdChar.properties.write);
      return await wait.future.timeout(CompanionFs.commandTimeout);
    } on TimeoutException {
      throw CompanionFsException(
        '设备响应超时（${CompanionFs.commandTimeout.inSeconds}s）'
        '${_chunks.isEmpty ? '：未收到首帧，请确认已配对/加密' : ''}',
      );
    } finally {
      _firstFrameTimer?.cancel();
      _firstFrameTimer = null;
      _wait = null;
      _waitTid = -1;
      _waitCmd = -1;
      _chunks.clear();
    }
  }

  /// 首帧看门狗触发：补写一次 Notify=on（每事务最多一次）。
  Future<void> _retryCccd() async {
    if (_cccdRetried) return;
    _cccdRetried = true;
    final char = _dataChar;
    if (char == null) return;
    await AppLog.w(_tag, '3 s 未收到 FS 首帧，补写 CCCD');
    try {
      await char.setNotifyValue(true);
    } catch (e) {
      await AppLog.w(_tag, '补写 CCCD 失败：$e');
    }
  }

  /// 处理 0xFF16 通知。
  void _onFrame(List<int> data) {
    final CompanionFsFrame frame;
    try {
      frame = CompanionFsFrame.parse(data);
    } catch (e) {
      unawaited(AppLog.w(_tag, 'FS 帧解析失败：$e'));
      return;
    }

    // WRITE_DATA 无响应；设备写失败时用 0x08 + ERR 主动报一次。
    if (frame.cmd == CompanionFs.writeData &&
        (frame.isErr || frame.status != 0)) {
      _writeError ??= CompanionFsException('设备写入失败', status: frame.status);
      return;
    }

    final wait = _wait;
    if (wait == null || wait.isCompleted) return;
    if (frame.tid != _waitTid || frame.cmd != _waitCmd) return;

    if (frame.isErr || frame.status != 0) {
      final error = CompanionFsException(
        '设备返回错误（cmd=0x${frame.cmd.toRadixString(16)}）',
        status: frame.status,
        partial: _concatChunks(),
      );
      _finishWait();
      wait.completeError(error);
      return;
    }

    if (_chunks.isEmpty) {
      // 固件偶发 LIST 后未清零 seq：单帧 LAST 且 seq<=1 仍视为完整回复。
      if (frame.seq != 0 && !(frame.isLast && frame.seq <= 1)) {
        final error = CompanionFsException(
          'FS 首帧 seq=${frame.seq}，应为 0（tid=${frame.tid}）',
          partial: _concatChunks(),
        );
        _finishWait();
        wait.completeError(error);
        return;
      }
    } else if (frame.seq != _expectSeq) {
      final error = CompanionFsException(
        'FS seq 不连续：期望 $_expectSeq，收到 ${frame.seq}（tid=${frame.tid}）',
        partial: _concatChunks(),
      );
      _finishWait();
      wait.completeError(error);
      return;
    }

    _chunks.add(frame.payload);
    _expectSeq = (frame.seq + 1) & 0xFFFF;
    if (frame.isLast) {
      final body = _concatChunks();
      _finishWait();
      wait.complete(body);
    }
  }

  /// 清空当前等待状态（但不置空 [_chunks]，调用方可能还要拼接）。
  void _finishWait() {
    _firstFrameTimer?.cancel();
    _firstFrameTimer = null;
    _wait = null;
    _waitTid = -1;
    _waitCmd = -1;
  }

  /// 清空等待状态与已收分片。
  void _clearWait() {
    _finishWait();
    _chunks.clear();
  }

  /// 拼接已收分片。
  Uint8List _concatChunks() {
    final total = _chunks.fold<int>(0, (sum, c) => sum + c.length);
    final out = Uint8List(total);
    var offset = 0;
    for (final chunk in _chunks) {
      out.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return out;
  }

  int _nextTid() {
    _tid = _tid >= 255 ? 1 : _tid + 1;
    return _tid;
  }

  /// 一次完整上传：WRITE_OPEN → WRITE_DATA… → WRITE_CLOSE。
  Future<void> _uploadOnce(
    String path,
    List<int> data, {
    required int crcAll,
    required bool resume,
    void Function(int done, int total)? onProgress,
  }) async {
    final pathBytes = CompanionFs.pathBytes(path);
    final openPayload = Uint8List(5 + pathBytes.length);
    openPayload.setRange(0, 4, CompanionFs.u32(data.length));
    openPayload[4] = resume ? CompanionFs.writeFlagResume : 0;
    openPayload.setRange(5, openPayload.length, pathBytes);

    final openReply = await _commandLocked(CompanionFs.writeOpen, openPayload);
    if (openReply.length < 8) {
      throw CompanionFsException('WRITE_OPEN 回复过短（${openReply.length} B）');
    }
    final deviceOffset = CompanionFs.readU32(openReply, 0);
    final deviceCrc = CompanionFs.readU32(openReply, 4);
    if (deviceOffset > data.length) {
      throw CompanionFsException(
        '续传偏移 $deviceOffset 超出本地文件 ${data.length}',
        status: 5,
        retryFromStart: true,
      );
    }
    if (resume &&
        deviceOffset > 0 &&
        !CompanionFs.resumePrefixMatches(data, deviceOffset, deviceCrc)) {
      throw CompanionFsException(
        '设备 .part 前缀 CRC 不符（offset=$deviceOffset）',
        status: 5,
        retryFromStart: true,
      );
    }

    onProgress?.call(deviceOffset, data.length);
    final tid = _lastTid;
    _writeError = null;
    final remaining = data.length - deviceOffset;
    await AppLog.i(
      _tag,
      'WRITE_OPEN $path resume=${resume ? 1 : 0} deviceOffset=$deviceOffset'
      ' total=${data.length}',
    );
    if (remaining > 0) {
      final dataChar = _dataChar;
      if (dataChar == null) {
        throw const CompanionFsUnavailableException('FS Data 特征缺失');
      }
      final chunkMax = maxDataPayload;
      final writeWithoutResponse = dataChar.properties.writeWithoutResponse;
      var wireOffset = 0;
      var seq = 0;
      while (wireOffset < remaining) {
        final error = _writeError;
        if (error != null) {
          throw _writeFailure(error, deviceOffset + wireOffset);
        }
        final count = math.min(chunkMax, remaining - wireOffset);
        final frame = Uint8List(CompanionFs.dataHeaderLen + count);
        frame[0] = CompanionFs.writeData;
        frame[1] = tid;
        frame[2] = 0;
        frame[3] = 0;
        frame.setRange(4, 6, CompanionFs.u16(seq & 0xFFFF));
        frame.setRange(6, 8, CompanionFs.u16(count));
        frame.setRange(
          CompanionFs.dataHeaderLen,
          frame.length,
          data,
          deviceOffset + wireOffset,
        );
        final isLast = wireOffset + count >= remaining;
        // 每 16 帧带一次响应作信用位，其余用 WRITE_NO_RSP 提升吞吐。
        final credit = (seq % 16) == 15;
        await dataChar.write(
          frame,
          withoutResponse: writeWithoutResponse && !isLast && !credit,
        );
        wireOffset += count;
        seq = (seq + 1) & 0xFFFF;
        onProgress?.call(deviceOffset + wireOffset, data.length);
      }
      final error = _writeError;
      if (error != null) throw _writeFailure(error, data.length);
    }

    await _commandLocked(CompanionFs.writeClose, CompanionFs.u32(crcAll));
  }

  /// 设备上报的 WRITE_DATA 错误：补上已发送字节数，便于界面显示断点。
  ///
  /// 这类错误不会自动整文件重传（[CompanionFsException.retryFromStart] 为
  /// false）：重试时重新走 WRITE_OPEN，由设备返回的 `.part` offset 续传。
  CompanionFsException _writeFailure(CompanionFsException error, int sent) {
    return CompanionFsException(
      '${error.message}（已发送 $sent 字节）',
      status: error.status,
      retryFromStart: false,
    );
  }
}

/// 0xFF11 / 0xFF12 的不可变快照，供界面监听。
@immutable
class CompanionStatusSnapshot {
  /// 创建快照。
  const CompanionStatusSnapshot({
    this.protoVersion,
    this.status,
    this.raw,
    this.notifyCount = 0,
    this.lastNotifyAt,
    this.subscribed = false,
  });

  /// 0xFF11 协议版本（小端 u16，如 0x0008）；未读到为 null。
  final int? protoVersion;

  /// 0xFF12 解析结果；不足 16 B 或未收到时为 null。
  final CompanionDeviceStatus? status;

  /// 0xFF12 原始字节。
  final Uint8List? raw;

  /// 0xFF12 Notify 累计计数。
  final int notifyCount;

  /// 最近一次 Notify 时间。
  final DateTime? lastNotifyAt;

  /// 当前是否已订上 0xFF12 CCCD。
  final bool subscribed;

  /// 空快照（未连接/未就绪）。
  static const CompanionStatusSnapshot empty = CompanionStatusSnapshot();
}

/// 一次「列目录 + 读文件」探测结果。
class CompanionFsProbe {
  /// 创建探测结果。
  const CompanionFsProbe({
    required this.rootEntries,
    required this.size,
    required this.data,
    required this.crc,
    required this.retries,
    required this.elapsed,
  });

  /// 根目录条目（LIST /）。
  final List<CompanionFsEntry> rootEntries;

  /// STAT 得到的当前文件大小（本轮 READ 的目标长度）。
  final int size;

  /// 读到的文件内容。
  final Uint8List data;

  /// [data] 的 CRC32（与 CompanionFs.crc32Part 一致，初值 0）。
  final int crc;

  /// 短读续读次数（每次设备少回一段并续读 +1）。
  final int retries;

  /// LIST + STAT + READ 的总耗时。
  final Duration elapsed;
}
