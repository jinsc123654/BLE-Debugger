import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/ble/ble_device_history.dart';
import 'package:sifli_companion/ble/ble_device_session.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 后台仍可收到的特征值通知事件（页面退出后由 [BleManager] 持有订阅）。
class BleNotifyEvent {
  /// 创建通知事件。
  BleNotifyEvent({
    required this.deviceId,
    required this.charKey,
    required this.bytes,
    required this.at,
  });

  /// 设备 id。
  final String deviceId;

  /// `remoteId + charUuid`。
  final String charKey;

  /// 原始字节。
  final List<int> bytes;

  /// 接收时间。
  final DateTime at;
}

/// 蓝牙门面：中心模式支持 **同时连接多个外设**。
///
/// 各设备的连接监听、自动重连、notify 订阅彼此独立，可并发 connect。
/// 离开设备页不断开；notify 由本类持有，便于后台继续收数。
class BleManager {
  /// 返回单例。
  factory BleManager() => _instance;

  static final BleManager _instance = BleManager._internal();

  /// 与 [BleManager.new] 相同的单例入口。
  static BleManager get instance => _instance;

  /// 创建内部单例实例。
  BleManager._internal();

  /// 适配器状态流订阅。
  StreamSubscription<BluetoothAdapterState>? _adapterSub;

  /// 最近一次已知的适配器状态缓存。
  BluetoothAdapterState _adapterState = BluetoothAdapterState.unknown;

  /// deviceId → 已连接设备。
  final Map<String, BluetoothDevice> _devices = {};

  /// deviceId → 连接状态订阅。
  final Map<String, StreamSubscription<BluetoothConnectionState>> _connSubs = {};

  /// 正在进行的连接 Future（同设备去重，不同设备可并行）。
  final Map<String, Future<BluetoothDevice>> _connecting = {};

  /// 活动连接列表变更通知。
  final ValueNotifier<List<BluetoothDevice>> connectionsListenable =
      ValueNotifier<List<BluetoothDevice>>(const []);

  /// 兼容旧 API：等同 [connectionsListenable]。
  ValueNotifier<List<BluetoothDevice>> get connectionListenable =>
      connectionsListenable;

  /// 是否允许意外断开后自动重连。
  bool _autoReconnectEnabled = false;

  /// 扫描结束后是否自动再开扫（设置页「循环搜索」）。
  final ValueNotifier<bool> loopScanListenable = ValueNotifier<bool>(false);

  /// deviceId → 已尝试重连次数。
  final Map<String, int> _reconnectAttempts = {};

  /// deviceId → 待触发的重连定时器。
  final Map<String, Timer> _reconnectTimers = {};

  /// 用户主动断开的设备 id（跳过自动重连）。
  final Set<String> _manualDisconnectIds = {};

  /// 单台设备最大自动重连次数。
  static const int _maxReconnectAttempts = 5;

  /// 特征 key → notify 订阅（由本类持有，页面退出不取消）。
  final Map<String, StreamSubscription<List<int>>> _notifySubs = {};

  /// 当前已开启 notify 的特征 key 集合。
  final Set<String> _notifyingKeys = {};

  /// 每台设备的收发会话（页面退出后仍保留，直到断开）。
  final Map<String, BleDeviceSession> _sessions = {};

  /// 后台循环发送世代号（递增即取消旧 pump）。
  final Map<String, int> _loopSendGeneration = {};

  /// 广播 notify 事件，供 UI 按设备过滤。
  final StreamController<BleNotifyEvent> _rxController =
      StreamController<BleNotifyEvent>.broadcast();

  /// 最近一次已知的适配器状态。
  BluetoothAdapterState get adapterState => _adapterState;

  /// 外围模式占用适配器时暂停中心扫描（阻止循环扫描自动重启）。
  bool _centralPaused = false;

  /// 中心扫描是否被外围模式暂停。
  bool get isCentralPaused => _centralPaused;

  /// 当前全部已连接设备。
  List<BluetoothDevice> get connectedDevices =>
      List<BluetoothDevice>.unmodifiable(_devices.values);

  /// 是否存在任意连接。
  bool get hasConnections => _devices.isNotEmpty;

  /// 兼容旧代码：返回最近连上的一台；无连接时为 null。
  BluetoothDevice? get connectedDevice =>
      _devices.isEmpty ? null : _devices.values.last;

  /// 是否已连接指定设备。
  bool isConnectedTo(BluetoothDevice device) =>
      _devices.containsKey(device.remoteId.str);

  /// 是否已连接指定 id。
  bool isConnectedId(String deviceId) => _devices.containsKey(deviceId);

  /// 当前正在 notify 的特征 key 集合。
  Set<String> get notifyingKeys => Set.unmodifiable(_notifyingKeys);

  /// 后台 notify 数据流（按 [BleNotifyEvent.deviceId] 过滤）。
  Stream<BleNotifyEvent> get notifyEvents => _rxController.stream;

  /// 获取或创建某设备的会话（连接期间日志/参数常驻）。
  BleDeviceSession sessionOf(String deviceId) {
    return _sessions.putIfAbsent(deviceId, () {
      final session = BleDeviceSession(deviceId);
      // 异步拉起磁盘中的发送历史（最多 100 条）。
      unawaited(session.ensureSendHistoryLoaded());
      return session;
    });
  }

  /// 已有会话；无则 null。
  BleDeviceSession? sessionOrNull(String deviceId) => _sessions[deviceId];

  /// 冷启动软初始化：关闭插件日志并订阅适配器状态。
  Future<void> init() async {
    FlutterBluePlus.setLogLevel(LogLevel.none);
    _adapterState = FlutterBluePlus.adapterStateNow;
    await _adapterSub?.cancel();
    _adapterSub = FlutterBluePlus.adapterState.listen((state) {
      _adapterState = state;
    });
    _autoReconnectEnabled =
        await CacheData().getBool(AppKeys.bleAutoReconnectKey) ?? false;
    loopScanListenable.value =
        await CacheData().getBool(AppKeys.bleLoopScanKey) ?? false;
  }

  /// 当前平台是否支持 BLE。
  Future<bool> isSupported() => FlutterBluePlus.isSupported;

  /// 申请扫描/连接所需权限。
  Future<bool> requestPermissions() async {
    if (kIsWeb) return true;

    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();
      return statuses.values.every((s) => s.isGranted || s.isLimited);
    }

    if (Platform.isIOS) {
      final status = await Permission.bluetooth.request();
      return status.isGranted || status.isLimited;
    }

    return true;
  }

  /// 申请外围广播相关权限（Android Advertise）。
  Future<bool> requestAdvertisePermissions() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    final statuses = await [
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
    ].request();
    return statuses.values.every((s) => s.isGranted || s.isLimited);
  }

  /// 打开蓝牙适配器（仅 Android 可主动请求；iOS 需用户在系统设置中开启）。
  Future<void> turnOn() async {
    if (!kIsWeb && Platform.isAndroid) {
      await FlutterBluePlus.turnOn();
    }
  }

  /// 开始扫描。
  ///
  /// [withKeywords] 非空时按名称关键字过滤；[timeout] 缺省取用户扫描周期（5–120 秒）；
  /// [continuousUpdates] 为 true 时持续刷新同一设备结果。
  /// 外围模式暂停中心时直接返回，不发起扫描。
  Future<void> startScan({
    List<String> withKeywords = const ['MyBike'],
    Duration? timeout,
    bool continuousUpdates = false,
  }) async {
    if (_centralPaused) return;

    final periodSec =
        await CacheData().getInt(AppKeys.bleScanPeriodSecKey) ?? 15;
    final effectiveTimeout =
        timeout ?? Duration(seconds: periodSec.clamp(5, 120));

    if (_centralPaused) return;

    if (withKeywords.isEmpty) {
      await FlutterBluePlus.startScan(
        timeout: effectiveTimeout,
        continuousUpdates: continuousUpdates,
      );
    } else {
      await FlutterBluePlus.startScan(
        withKeywords: withKeywords,
        timeout: effectiveTimeout,
        continuousUpdates: continuousUpdates,
      );
    }
  }

  /// 暂停中心：停扫（可选断开），并禁止自动再扫，直到 [resumeCentral]。
  Future<void> pauseCentral({bool disconnect = true}) async {
    _centralPaused = true;
    try {
      await stopScan();
    } catch (_) {}
    if (disconnect) {
      try {
        await disconnectAll();
      } catch (_) {}
    }
  }

  /// 恢复中心扫描能力（不自动开扫，由设备页按需启动）。
  void resumeCentral() {
    _centralPaused = false;
  }

  /// 停止扫描。
  Future<void> stopScan() => FlutterBluePlus.stopScan();

  /// 是否正在扫描。
  Stream<bool> get isScanning => FlutterBluePlus.isScanning;

  /// 当前是否正在扫描。
  bool get isScanningNow => FlutterBluePlus.isScanningNow;

  /// 扫描结果流。
  Stream<List<ScanResult>> get scanResults => FlutterBluePlus.scanResults;

  /// 将 [_devices] 快照推送到 [connectionsListenable]。
  void _publishConnections() {
    connectionsListenable.value = List<BluetoothDevice>.unmodifiable(
      _devices.values.toList(),
    );
  }

  /// 连接设备（不同设备可并发；同设备合并为一次 Future）。
  ///
  /// 不会断开其它已连接外设。连接前会停扫（系统限制），调用方返回后可再扫。
  Future<BluetoothDevice> connect(BluetoothDevice device) {
    final id = device.remoteId.str;
    final inflight = _connecting[id];
    if (inflight != null) return inflight;

    final future = _connectImpl(device).whenComplete(() {
      _connecting.remove(id);
    });
    _connecting[id] = future;
    return future;
  }

  /// 实际连接流程：复用已连、重试清 GATT、登记会话并协商 MTU。
  Future<BluetoothDevice> _connectImpl(BluetoothDevice device) async {
    final id = device.remoteId.str;
    _manualDisconnectIds.remove(id);
    _reconnectTimers[id]?.cancel();
    _reconnectTimers.remove(id);

    final preferred = await preferredMtuFor(id);

    // 已连接（含系统侧仍连着但本类未登记）则直接复用，并补协商 MTU。
    if (device.isConnected) {
      _devices[id] = device;
      sessionOf(id);
      _publishConnections();
      _listenConnection(device);
      await _applyMtu(device, preferred: preferred);
      await _requestHighConnectionPriority(device);
      return device;
    }

    await stopScan();
    // 停扫 / 上次 GATT close 后稍等，降低 Android status=133。
    await Future<void>.delayed(const Duration(milliseconds: 350));

    Object? lastError;
    const maxAttempts = 3;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (device.isConnected) break;

      // 清掉半开/残留 GATT，再连（日志里 133 常与旧 clientIf 冲突有关）。
      try {
        await device.disconnect();
      } catch (_) {}
      await Future<void>.delayed(
        Duration(milliseconds: attempt == 1 ? 250 : 400 * attempt),
      );

      try {
        // 把用户偏好直接传给 connect，避免插件默认 512，并抢在部分机型自动谈满之前请求
        await device.connect(
          license: License.nonprofit,
          autoConnect: false,
          timeout: const Duration(seconds: 15),
          mtu: preferred,
        );
        lastError = null;
        break;
      } catch (e) {
        lastError = e;
        if (attempt == maxAttempts) break;
      }
    }

    if (!device.isConnected) {
      throw lastError ?? StateError('BLE connect failed');
    }

    _devices[id] = device;
    final session = sessionOf(id);
    _publishConnections();
    await CacheData().setString(AppKeys.lastBleDeviceIdKey, id);
    final name = device.platformName.isNotEmpty
        ? device.platformName
        : id;
    await BleDeviceHistory().upsert(id: id, name: name);
    _reconnectAttempts[id] = 0;

    // connect(mtu:) 已请求一次；再同步实际值，必要时补请求一次
    session.mtu = device.mtuNow;
    if (device.mtuNow != preferred) {
      await _applyMtu(device, preferred: preferred);
    }
    await _requestHighConnectionPriority(device);
    _listenConnection(device);
    return device;
  }

  /// Android：请求高连接优先级，缩短连接间隔以提升无响应写入吞吐。
  Future<void> _requestHighConnectionPriority(BluetoothDevice device) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await device.requestConnectionPriority(
        connectionPriorityRequest: ConnectionPriority.high,
      );
    } catch (_) {}
  }

  /// 按用户偏好向已连接设备请求 MTU，并写回会话。
  ///
  /// Android 上若当前 MTU 已更高，系统通常**不能下调**，只能读回实际值；
  /// 下调需断开后按偏好重连（见连接页「修改 MTU」）。
  Future<void> _applyMtu(
    BluetoothDevice device, {
    int? preferred,
  }) async {
    final id = device.remoteId.str;
    final session = sessionOf(id);
    if (kIsWeb) {
      session.mtu = device.mtuNow;
      return;
    }
    if (!(Platform.isAndroid || Platform.isLinux)) {
      session.mtu = device.mtuNow;
      return;
    }
    final want = preferred ?? await preferredMtuFor(id);
    try {
      final negotiated = await device.requestMtu(want, predelay: 0.15);
      session.mtu = negotiated;
    } catch (_) {
      try {
        session.mtu = device.mtuNow;
      } catch (_) {}
    }
  }

  /// 读取设备偏好 MTU：单设备曾「修改 MTU」则用该值，否则用设置里的默认。
  Future<int> preferredMtuFor(String deviceId) async {
    final cached =
        await CacheData().getInt('${AppKeys.bleMtuPrefix}$deviceId');
    final defaultMtu =
        await CacheData().getInt(AppKeys.bleDefaultMtuKey) ?? 517;
    return (cached ?? defaultMtu).clamp(23, 517);
  }

  /// 保存用户偏好 MTU（不断开协商结果覆盖）。
  Future<void> savePreferredMtu(String deviceId, int mtu) async {
    await CacheData().setInt(
      '${AppKeys.bleMtuPrefix}$deviceId',
      mtu.clamp(23, 517),
    );
  }

  /// 清除单设备 MTU 偏好，之后回退到全局默认。
  Future<void> clearPreferredMtu(String deviceId) async {
    await CacheData().remove('${AppKeys.bleMtuPrefix}$deviceId');
  }

  /// 对已连接设备再次请求偏好 MTU（无法保证下调成功）。
  Future<int?> requestPreferredMtu(BluetoothDevice device) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isLinux)) {
      return device.mtuNow;
    }
    try {
      final preferred = await preferredMtuFor(device.remoteId.str);
      final negotiated = await device.requestMtu(preferred, predelay: 0.15);
      sessionOf(device.remoteId.str).mtu = negotiated;
      return negotiated;
    } catch (_) {
      return device.mtuNow;
    }
  }

  /// 断开并以指定偏好 MTU 重连（Android 下调 MTU 的可靠方式）。
  ///
  /// 保留会话日志；清空服务缓存与 notify，重连后由连接页重新 discover。
  Future<BluetoothDevice> reconnectWithMtu(
    BluetoothDevice device,
    int preferredMtu,
  ) async {
    final id = device.remoteId.str;
    await savePreferredMtu(id, preferredMtu);

    final session = sessionOf(id);
    session.services = null;

    _manualDisconnectIds.add(id);
    _reconnectTimers[id]?.cancel();
    _reconnectTimers.remove(id);
    _reconnectAttempts.remove(id);

    final keys = _notifyingKeys
        .where((k) => k.startsWith(id))
        .toList(growable: false);
    for (final key in keys) {
      _notifySubs[key]?.cancel();
      _notifySubs.remove(key);
      _notifyingKeys.remove(key);
    }
    _stopLoopSend(id);

    try {
      await device.disconnect();
    } catch (_) {}
    _removeDeviceLocal(id);

    await Future<void>.delayed(const Duration(milliseconds: 450));
    return connect(BluetoothDevice.fromId(id));
  }

  /// 监听单台设备连接状态；意外断开时按策略调度自动重连。
  void _listenConnection(BluetoothDevice device) {
    final id = device.remoteId.str;
    _connSubs[id]?.cancel();
    _connSubs[id] = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        final wasTracked = _devices.containsKey(id);
        _removeDeviceLocal(id);
        _clearNotifyForDevice(id);
        if (wasTracked &&
            !_manualDisconnectIds.contains(id) &&
            _autoReconnectEnabled) {
          _scheduleReconnect(id);
        }
      }
    });
  }

  /// 从本类登记表移除设备并取消连接订阅（不断开系统侧）。
  void _removeDeviceLocal(String id) {
    _devices.remove(id);
    _connSubs[id]?.cancel();
    _connSubs.remove(id);
    _publishConnections();
  }

  /// 清理该设备的 notify 订阅、循环发送与会话。
  void _clearNotifyForDevice(String deviceId) {
    final keys = _notifyingKeys
        .where((k) => k.startsWith(deviceId))
        .toList(growable: false);
    for (final key in keys) {
      _notifySubs[key]?.cancel();
      _notifySubs.remove(key);
      _notifyingKeys.remove(key);
    }
    _stopLoopSend(deviceId);
    final session = _sessions.remove(deviceId);
    session?.dispose();
  }

  /// 释放全部 notify、循环发送与会话（dispose / 全量清理用）。
  void _clearAllNotifySessions() {
    for (final id in _loopSendGeneration.keys.toList()) {
      _stopLoopSend(id);
    }
    for (final s in _notifySubs.values) {
      s.cancel();
    }
    _notifySubs.clear();
    _notifyingKeys.clear();
    for (final s in _sessions.values) {
      s.dispose();
    }
    _sessions.clear();
  }

  /// 将 notify 写入会话并广播给 [notifyEvents] 监听者。
  void _emitNotify(BleNotifyEvent event) {
    // 始终写入设备会话，页面退出不清空；UI 通过 session 监听刷新。
    sessionOf(event.deviceId).appendRx(event.bytes);
    if (!_rxController.isClosed) {
      _rxController.add(event);
    }
  }

  /// 启动/停止该设备的后台循环发送。
  void setLoopSend(String deviceId, bool enabled) {
    final session = sessionOf(deviceId);
    session.loopSend = enabled;
    if (enabled) {
      // 循环发送只记一条（开启时），后续周期发送不再写入历史。
      session.addSendHistory(text: session.inputText, fromLoop: true);
      final device = _devices[deviceId];
      if (device != null) {
        unawaited(_requestHighConnectionPriority(device));
      }
    }
    session.touch();
    _stopLoopSend(deviceId);
    if (!enabled) return;
    final gen = (_loopSendGeneration[deviceId] ?? 0) + 1;
    _loopSendGeneration[deviceId] = gen;
    // 串行泵：写完再按间隔发下一包，避免 Timer 叠写；吞吐受连接间隔限制。
    unawaited(_loopSendPump(deviceId, gen));
  }

  /// 循环发送泵：单包写完后等待剩余间隔，再发下一包。
  Future<void> _loopSendPump(String deviceId, int generation) async {
    while (true) {
      if (_loopSendGeneration[deviceId] != generation) return;
      final session = _sessions[deviceId];
      if (session == null || !session.loopSend) return;

      final delayMs = session.loopDelayMs.clamp(1, 60000);
      final sw = Stopwatch()..start();
      try {
        await sendFromSession(deviceId).timeout(const Duration(seconds: 5));
      } catch (_) {}

      if (_loopSendGeneration[deviceId] != generation) return;
      if (!(_sessions[deviceId]?.loopSend ?? false)) return;

      final wait = delayMs - sw.elapsedMilliseconds;
      if (wait > 0) {
        await Future<void>.delayed(Duration(milliseconds: wait));
      }
    }
  }

  /// 停止指定设备的后台循环发送。
  void _stopLoopSend(String deviceId) {
    _loopSendGeneration[deviceId] =
        (_loopSendGeneration[deviceId] ?? 0) + 1;
  }

  /// 按会话参数向该设备发送一帧（页面与后台循环共用）。
  ///
  /// [recordHistory] 为 true 时写入发送历史（手动发送 / 历史页重发）。
  Future<bool> sendFromSession(
    String deviceId, {
    bool recordHistory = false,
  }) async {
    final session = _sessions[deviceId];
    if (session == null) return false;
    final c = session.findWriteCharacteristic();
    if (c == null) return false;
    final text = session.inputText;
    if (text.isEmpty) return false;
    final encoded = BlePayloadCodec.encode(text, session.sendFormat);
    if (encoded == null) {
      session.recordTxFail(0);
      return false;
    }
    final payload = BlePayloadCodec.appendLineEnding(
      encoded,
      session.lineEnding,
    );
    final withoutRsp = session.writeMode == BleWriteMode.withoutResponse;
    try {
      await writeCharacteristic(c, payload, withoutResponse: withoutRsp);
      session.recordTxOk(payload.length);
      session.appendTx(payload);
      if (recordHistory) {
        session.addSendHistory(text: text, fromLoop: false);
      }
      return true;
    } catch (_) {
      session.recordTxFail(payload.length);
      return false;
    }
  }

  /// 用历史条目的内容再发一次（并记入新的历史时间）。
  Future<bool> resendHistory(String deviceId, BleSendHistoryEntry entry) async {
    final session = sessionOf(deviceId);
    session.inputText = entry.text;
    session.sendFormat = entry.sendFormat;
    session.writeMode = entry.writeMode;
    session.touch();
    return sendFromSession(deviceId, recordHistory: true);
  }

  /// 按退避间隔调度自动重连（达 [_maxReconnectAttempts] 则停止）。
  void _scheduleReconnect(String deviceId) {
    final attempts = _reconnectAttempts[deviceId] ?? 0;
    if (attempts >= _maxReconnectAttempts) return;
    _reconnectTimers[deviceId]?.cancel();
    final delay = Duration(seconds: 2 + attempts * 2);
    _reconnectTimers[deviceId] = Timer(delay, () async {
      _reconnectAttempts[deviceId] = attempts + 1;
      try {
        final device = BluetoothDevice.fromId(deviceId);
        await connect(device);
      } catch (_) {
        if (_autoReconnectEnabled &&
            !_manualDisconnectIds.contains(deviceId)) {
          _scheduleReconnect(deviceId);
        }
      }
    });
  }

  /// 更新自动重连开关（同时写 KV）。
  Future<void> setAutoReconnect(bool enabled) async {
    _autoReconnectEnabled = enabled;
    await CacheData().setBool(AppKeys.bleAutoReconnectKey, enabled);
    if (!enabled) {
      for (final t in _reconnectTimers.values) {
        t.cancel();
      }
      _reconnectTimers.clear();
      _reconnectAttempts.clear();
    }
  }

  /// 是否开启自动重连。
  bool get autoReconnectEnabled => _autoReconnectEnabled;

  /// 是否开启循环搜索。
  bool get loopScanEnabled => loopScanListenable.value;

  /// 更新循环搜索开关（同时写 KV；设备页即时生效）。
  Future<void> setLoopScan(bool enabled) async {
    loopScanListenable.value = enabled;
    await CacheData().setBool(AppKeys.bleLoopScanKey, enabled);
  }

  /// 断开指定设备；[device] 为 null 时断开全部。
  Future<void> disconnect([BluetoothDevice? device]) async {
    if (device == null) {
      await disconnectAll();
      return;
    }
    final id = device.remoteId.str;
    _manualDisconnectIds.add(id);
    _reconnectTimers[id]?.cancel();
    _reconnectTimers.remove(id);
    _reconnectAttempts.remove(id);
    // 先停循环，避免断开过程中写请求继续堆积。
    final session = _sessions[id];
    if (session != null && session.loopSend) {
      session.loopSend = false;
      session.touch();
    }
    _stopLoopSend(id);
    try {
      await device.disconnect().timeout(const Duration(seconds: 3));
    } catch (_) {}
    _removeDeviceLocal(id);
    _clearNotifyForDevice(id);
  }

  /// 断开全部活动连接（切换外围模式等场景）。
  Future<void> disconnectAll() async {
    final targets = _devices.values.toList(growable: false);
    // 并行断开，互不等待串行完成。
    await Future.wait(
      targets.map((d) => disconnect(d)),
      eagerError: false,
    );
  }

  /// 发现 GATT 服务。
  Future<List<BluetoothService>> discoverServices(BluetoothDevice device) {
    return device.discoverServices();
  }

  /// 读取特征。
  Future<List<int>> readCharacteristic(BluetoothCharacteristic c) => c.read();

  /// 写入特征。
  Future<void> writeCharacteristic(
    BluetoothCharacteristic c,
    List<int> value, {
    bool withoutResponse = false,
  }) {
    return c.write(value, withoutResponse: withoutResponse);
  }

  /// 特征 key：`remoteId + uuid`。
  String charKeyOf(BluetoothCharacteristic c) => c.remoteId.str + c.uuid.str;

  /// 是否已对该特征开启 notify（由本类持有订阅）。
  bool isNotifying(BluetoothCharacteristic c) =>
      _notifyingKeys.contains(charKeyOf(c));

  /// 订阅/取消 notify；订阅由 [BleManager] 持有，页面退出不断开、不取消。
  Future<bool> setNotify(BluetoothCharacteristic c, bool enable) async {
    final key = charKeyOf(c);
    if (enable) {
      final ok = await c.setNotifyValue(true);
      await _notifySubs[key]?.cancel();
      _notifySubs[key] = c.onValueReceived.listen((bytes) {
        _emitNotify(
          BleNotifyEvent(
            deviceId: c.remoteId.str,
            charKey: key,
            bytes: List<int>.from(bytes),
            at: DateTime.now(),
          ),
        );
      });
      _notifyingKeys.add(key);
      return ok;
    }
    await _notifySubs[key]?.cancel();
    _notifySubs.remove(key);
    _notifyingKeys.remove(key);
    return c.setNotifyValue(false);
  }

  /// 取消适配器状态订阅并清理全部会话。
  Future<void> dispose() async {
    await _adapterSub?.cancel();
    _adapterSub = null;
    for (final t in _reconnectTimers.values) {
      t.cancel();
    }
    _reconnectTimers.clear();
    for (final s in _connSubs.values) {
      await s.cancel();
    }
    _connSubs.clear();
    _devices.clear();
    _clearAllNotifySessions();
    await _rxController.close();
    connectionsListenable.dispose();
  }
}
