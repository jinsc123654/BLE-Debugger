import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Offset;

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/ble/ble_adapter_name.dart';
import 'package:sifli_companion/ble/ble_device_session.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_presets.dart';
import 'package:sifli_companion/log/app_log.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 外围模式特征配置。
class PeripheralCharConfig {
  /// 创建外围特征配置。
  ///
  /// [valueHex] 为兼容旧配置：若未单独指定读写值，则读写通知共用该 Hex。
  PeripheralCharConfig({
    required this.uuid,
    this.readable = true,
    this.writable = true,
    this.notifiable = true,
    String? valueHex,
    String? readValue,
    this.readFormat = 'hex',
    String? notifyValue,
    this.notifyFormat = 'hex',
    this.notifyAuto = false,
    this.notifyIntervalMs = 1000,
    this.notifyAutoInc = false,
  })  : valueHex = valueHex ?? '48656C6C6F',
        readValue = readValue ?? valueHex ?? '48656C6C6F',
        notifyValue = notifyValue ?? valueHex ?? readValue ?? '48656C6C6F';

  /// 特征 UUID（完整 128 位或短 UUID 字符串）。
  String uuid;

  /// 是否允许读。
  bool readable;

  /// 是否允许写（含 write / writeWithoutResponse）。
  bool writable;

  /// 是否允许 notify。
  bool notifiable;

  /// 兼容旧字段：与 [readValue]/[notifyValue] 同步的 Hex（无空格）。
  String valueHex;

  /// 读应答原文（按 [readFormat] 解释）。
  String readValue;

  /// 读应答格式：`hex` / `ascii`。
  String readFormat;

  /// 通知推送原文（按 [notifyFormat] 解释）。
  String notifyValue;

  /// 通知格式：`hex` / `ascii`。
  String notifyFormat;

  /// 是否按间隔自动 notify。
  bool notifyAuto;

  /// 自动 notify 间隔（毫秒）。
  int notifyIntervalMs;

  /// 每次自动 notify 后是否自增载荷。
  bool notifyAutoInc;

  /// 序列化为持久化 JSON。
  Map<String, dynamic> toJson() => {
        'uuid': uuid,
        'readable': readable,
        'writable': writable,
        'notifiable': notifiable,
        'valueHex': valueHex,
        'readValue': readValue,
        'readFormat': readFormat,
        'notifyValue': notifyValue,
        'notifyFormat': notifyFormat,
        'notifyAuto': notifyAuto,
        'notifyIntervalMs': notifyIntervalMs,
        'notifyAutoInc': notifyAutoInc,
      };

  /// 从 JSON 创建；旧配置仅有 [valueHex] 时读写通知共用。
  factory PeripheralCharConfig.fromJson(Map<String, dynamic> json) {
    final legacyHex = json['valueHex'] as String? ?? '48656C6C6F';
    return PeripheralCharConfig(
      uuid: json['uuid'] as String? ?? '',
      readable: json['readable'] as bool? ?? true,
      writable: json['writable'] as bool? ?? true,
      notifiable: json['notifiable'] as bool? ?? true,
      valueHex: legacyHex,
      readValue: json['readValue'] as String? ?? legacyHex,
      readFormat: json['readFormat'] as String? ?? 'hex',
      notifyValue: json['notifyValue'] as String? ?? legacyHex,
      notifyFormat: json['notifyFormat'] as String? ?? 'hex',
      notifyAuto: json['notifyAuto'] as bool? ?? false,
      notifyIntervalMs: (json['notifyIntervalMs'] as num?)?.toInt() ?? 1000,
      notifyAutoInc: json['notifyAutoInc'] as bool? ?? false,
    );
  }

  static BlePayloadFormat _formatOf(String raw) =>
      raw == 'ascii' ? BlePayloadFormat.ascii : BlePayloadFormat.hex;

  Uint8List _encode(String text, String format) =>
      BlePayloadCodec.encode(text, _formatOf(format)) ?? Uint8List(0);

  static const int _maxPayloadBytes = 512;

  Uint8List _clampPayload(Uint8List bytes) {
    if (bytes.length <= _maxPayloadBytes) return bytes;
    return Uint8List.fromList(bytes.sublist(0, _maxPayloadBytes));
  }

  /// 读请求应答字节。
  Uint8List get readBytes => _clampPayload(_encode(readValue, readFormat));

  /// 通知推送字节。
  Uint8List get notifyBytes =>
      _clampPayload(_encode(notifyValue, notifyFormat));

  /// 兼容旧代码：等同 [readBytes]。
  Uint8List get valueBytes => readBytes;

  /// 用二进制更新通知（及兼容 [valueHex]）；模拟器推送时调用。
  void applyNotifyBytes(Uint8List value, {bool alsoRead = false}) {
    final hex = value
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    notifyValue = hex;
    notifyFormat = 'hex';
    valueHex = hex;
    if (alsoRead) {
      readValue = hex;
      readFormat = 'hex';
    }
  }

  /// 自增通知载荷（ASCII 纯数字则 +1；否则按末字节进位）。
  ///
  /// 非数字 ASCII 在字节域自增；若出现非可打印字节则改存 Hex，
  /// 避免 `String`↔UTF-8 往返把单字节扩成多字节直至内存爆炸。
  void bumpNotifyValue() {
    if (notifyFormat == 'ascii') {
      final n = int.tryParse(notifyValue.trim());
      if (n != null) {
        notifyValue = '${n + 1}';
        return;
      }
    }
    var bytes = Uint8List.fromList(notifyBytes);
    if (bytes.isEmpty) {
      notifyValue = notifyFormat == 'hex' ? '00' : '0';
      return;
    }
    // 安全上限：防止异常状态下继续膨胀
    if (bytes.length > 512) {
      bytes = Uint8List.fromList(bytes.sublist(bytes.length - 512));
    }
    for (var i = bytes.length - 1; i >= 0; i--) {
      final next = (bytes[i] + 1) & 0xFF;
      bytes[i] = next;
      if (next != 0) break;
    }
    _setNotifyFromRawBytes(bytes);
  }

  /// 用原始字节写回 [notifyValue]，在可打印 ASCII 与 Hex 间安全切换。
  void _setNotifyFromRawBytes(Uint8List bytes) {
    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    valueHex = hex;
    final printable = bytes.every((b) => b >= 0x20 && b <= 0x7e);
    if (notifyFormat == 'ascii' && printable) {
      notifyValue = String.fromCharCodes(bytes);
    } else {
      notifyFormat = 'hex';
      notifyValue = hex;
    }
  }
}

/// 外围模式服务配置。
class PeripheralServiceConfig {
  /// 创建外围服务配置。
  PeripheralServiceConfig({
    required this.uuid,
    List<PeripheralCharConfig>? characteristics,
  }) : characteristics = characteristics ?? [];

  /// 服务 UUID。
  String uuid;

  /// 该服务下的特征列表。
  List<PeripheralCharConfig> characteristics;

  /// 序列化为持久化 JSON。
  Map<String, dynamic> toJson() => {
        'uuid': uuid,
        'characteristics': characteristics.map((c) => c.toJson()).toList(),
      };

  /// 从 JSON 创建服务及其特征。
  factory PeripheralServiceConfig.fromJson(Map<String, dynamic> json) {
    final chars = (json['characteristics'] as List<dynamic>? ?? [])
        .map((e) => PeripheralCharConfig.fromJson(e as Map<String, dynamic>))
        .toList();
    return PeripheralServiceConfig(
      uuid: json['uuid'] as String? ?? '',
      characteristics: chars,
    );
  }
}

/// 外围模式完整配置（设备名 + 服务）。
class PeripheralProfile {
  /// 创建外围配置；未指定服务时使用默认 FFF0/FFF1。
  PeripheralProfile({
    this.deviceName = 'SiFliDbg',
    this.presetId = 'custom',
    List<String>? advertiseServiceUuids,
    List<PeripheralServiceConfig>? services,
  })  : advertiseServiceUuids = advertiseServiceUuids ?? const [],
        services = services ??
            [
              PeripheralServiceConfig(
                uuid: '0000FFF0-0000-1000-8000-00805F9B34FB',
                characteristics: [
                  PeripheralCharConfig(
                    uuid: '0000FFF1-0000-1000-8000-00805F9B34FB',
                  ),
                ],
              ),
            ];

  /// 广播与 GAP 设备名。
  String deviceName;

  /// 预设 ID（见 [PeripheralPresetId] 持久化名）。
  String presetId;

  /// 写入广播包的服务 UUID；空则使用 [services] 全部。
  List<String> advertiseServiceUuids;

  /// GATT 服务列表。
  List<PeripheralServiceConfig> services;

  /// 序列化为持久化 JSON。
  Map<String, dynamic> toJson() => {
        'deviceName': deviceName,
        'presetId': presetId,
        'advertiseServiceUuids': advertiseServiceUuids,
        'services': services.map((s) => s.toJson()).toList(),
      };

  /// 从 JSON 创建；服务列表为空时回退默认服务。
  factory PeripheralProfile.fromJson(Map<String, dynamic> json) {
    final services = (json['services'] as List<dynamic>? ?? [])
        .map((e) => PeripheralServiceConfig.fromJson(e as Map<String, dynamic>))
        .toList();
    final adv = (json['advertiseServiceUuids'] as List<dynamic>? ?? [])
        .map((e) => '$e')
        .where((e) => e.isNotEmpty)
        .toList();
    return PeripheralProfile(
      deviceName: json['deviceName'] as String? ?? 'SiFliDbg',
      presetId: json['presetId'] as String? ?? 'custom',
      advertiseServiceUuids: adv,
      services: services.isEmpty ? null : services,
    );
  }

  /// 按特征 UUID（忽略大小写与连字符）查找配置。
  PeripheralCharConfig? findChar(String characteristicId) {
    final needle = _expandUuidKey(characteristicId);
    for (final s in services) {
      for (final c in s.characteristics) {
        if (_expandUuidKey(c.uuid) == needle) return c;
      }
    }
    return null;
  }

  static String _expandUuidKey(String id) {
    var s = id.toLowerCase().replaceAll('-', '');
    if (s.length == 4) {
      s = '0000${s}00001000800000805f9b34fb';
    } else if (s.length == 8) {
      s = '${s}00001000800000805f9b34fb';
    }
    return s;
  }
}

/// Android BLE 外围（GATT Server）封装。
///
/// 使用 [bluetooth_low_energy] 的 [PeripheralManager]；中心模式仍走
/// [flutter_blue_plus] / [BleManager]。启动广播前会停扫并断开中心连接。
///
/// 启停操作串行化，避免连点造成双 GATT Server / 广播竞态。
class BlePeripheralManager extends ChangeNotifier {
  /// 返回单例。
  factory BlePeripheralManager() => _instance;

  static final BlePeripheralManager _instance = BlePeripheralManager._();

  /// 创建内部单例实例。
  BlePeripheralManager._();

  /// 与 [BlePeripheralManager.new] 相同的单例入口。
  static BlePeripheralManager get instance => _instance;

  /// 底层外围管理器；[initialize] 成功后非空。
  PeripheralManager? _manager;

  /// 读/写/notify 状态等事件订阅。
  final List<StreamSubscription<dynamic>> _subs = [];

  /// 是否已完成权限与事件监听初始化。
  bool _initialized = false;

  /// 单飞初始化。
  Future<bool>? _initFuture;

  /// 启停互斥链。
  Future<void> _gate = Future<void>.value();

  /// 当前是否正在广播。
  bool _advertising = false;

  /// 当前生效的外围配置。
  PeripheralProfile _profile = PeripheralProfile();

  /// 是否已从 KV 装载过配置（避免 initialize 再次覆盖内存配置）。
  bool _profileLoaded = false;

  /// 运行时 GATT 特征引用，用于 notify。
  final Map<String, GATTCharacteristic> _liveChars = {};

  /// 已开启 notify 的中心端（按特征 UUID）。
  final Map<String, Set<Central>> _subscribers = {};

  /// 模拟 tick 是否正在执行（防止周期叠推导致停播卡死）。
  bool _simTickRunning = false;

  /// 当前已连接的中心（uuid → Central）。
  final Map<String, Central> _connected = {};

  /// 当前行为模拟器。
  PeripheralSimulator? _simulator;

  /// 模拟定时器。
  Timer? _simTimer;

  /// 收发包速率滚动定时器。
  Timer? _rateTimer;

  /// 收发日志（与中心模式 [BleLogEntry] 对齐）。
  final List<BleLogEntry> _ioLogs = [];

  static const int _maxIoLogs = 1000;

  /// 显示解码格式。
  BlePayloadFormat displayFormat = BlePayloadFormat.ascii;

  /// 发送（Notify）编码格式。
  BlePayloadFormat sendFormat = BlePayloadFormat.hex;

  /// 发送输入框内容。
  String inputText = '';

  /// 当前 Notify 目标特征 UUID。
  String? notifyCharUuid;

  /// 是否在日志中显示发送行。
  bool showSend = true;

  /// 自动滚到顶。
  bool autoScroll = true;

  /// 简化显示。
  bool simplify = false;

  /// 暂停 UI 刷新（仍写日志）。
  bool paused = false;

  /// 发送面板是否展开。
  bool sendPanelExpanded = false;

  /// 发送 FAB 相对内容区左上角的位置；`null` 表示默认右下角。
  Offset? sendFabOffset;

  int rxPackets = 0;
  int rxBytes = 0;
  int txOkPackets = 0;
  int txOkBytes = 0;
  int txFailPackets = 0;
  int txFailBytes = 0;

  final List<int> _rxPerSecond = List<int>.generate(5, (_) => 0);
  final List<int> _txPerSecond = List<int>.generate(5, (_) => 0);
  int _rateEpochSec = 0;
  Timer? _uiNotifyTimer;

  /// 当前是否正在广播。
  bool get isAdvertising => _advertising;

  /// 当前外围配置（可变；修改后应 [saveProfile]）。
  PeripheralProfile get profile => _profile;

  /// 当前模拟器（应用预设后非空）。
  PeripheralSimulator? get simulator => _simulator;

  /// 已连接中心数量。
  int get connectedCentralCount => _connected.length;

  /// 收发日志（新→旧，与中心模式一致）。
  List<BleLogEntry> get ioLogs => List.unmodifiable(_ioLogs);

  /// 近 5 秒 RX 包/秒。
  List<int> get rxPerSecondHistory => List.unmodifiable(_rxPerSecond);

  /// 近 5 秒 TX 包/秒。
  List<int> get txPerSecondHistory => List.unmodifiable(_txPerSecond);

  /// 触达 UI（供页面改偏好后刷新）。
  void touch() => notifyListeners();

  /// 设置暂停；恢复时立即刷新。
  void setPaused(bool value) {
    paused = value;
    notifyListeners();
  }

  /// 清空收发日志与统计。
  void clearIoLogs() {
    _ioLogs.clear();
    rxPackets = rxBytes = 0;
    txOkPackets = txOkBytes = 0;
    txFailPackets = txFailBytes = 0;
    for (var i = 0; i < _rxPerSecond.length; i++) {
      _rxPerSecond[i] = 0;
      _txPerSecond[i] = 0;
    }
    _rateEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    notifyListeners();
  }

  String _nowTs() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(n.hour)}:${two(n.minute)}:${two(n.second)}.'
        '${n.millisecond.toString().padLeft(3, '0')}';
  }

  void _scheduleUiNotify() {
    if (paused) return;
    _uiNotifyTimer?.cancel();
    _uiNotifyTimer = Timer(const Duration(milliseconds: 50), () {
      notifyListeners();
    });
  }

  void _rollRateBuckets() {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (_rateEpochSec == 0) {
      _rateEpochSec = nowSec;
      return;
    }
    final gap = nowSec - _rateEpochSec;
    if (gap <= 0) return;
    if (gap >= _rxPerSecond.length) {
      for (var i = 0; i < _rxPerSecond.length; i++) {
        _rxPerSecond[i] = 0;
        _txPerSecond[i] = 0;
      }
    } else {
      for (var i = 0; i < gap; i++) {
        _rxPerSecond.removeAt(0);
        _rxPerSecond.add(0);
        _txPerSecond.removeAt(0);
        _txPerSecond.add(0);
      }
    }
    _rateEpochSec = nowSec;
  }

  void _appendIoRx(Uint8List bytes) {
    _rollRateBuckets();
    _rxPerSecond[_rxPerSecond.length - 1]++;
    rxPackets++;
    rxBytes += bytes.length;
    final text = BlePayloadCodec.decode(bytes, displayFormat);
    _ioLogs.insert(
      0,
      BleLogEntry(
        ts: _nowTs(),
        kind: BleLogKind.rx,
        text: text,
        bytes: bytes.length,
        payload: List<int>.from(bytes),
      ),
    );
    if (_ioLogs.length > _maxIoLogs) {
      _ioLogs.removeRange(_maxIoLogs, _ioLogs.length);
    }
    _scheduleUiNotify();
  }

  void _appendIoTx(Uint8List bytes, {bool ok = true}) {
    _rollRateBuckets();
    if (ok) {
      _txPerSecond[_txPerSecond.length - 1]++;
      txOkPackets++;
      txOkBytes += bytes.length;
    } else {
      txFailPackets++;
      txFailBytes += bytes.length;
    }
    if (!showSend) {
      _scheduleUiNotify();
      return;
    }
    final text = BlePayloadCodec.decode(bytes, displayFormat);
    _ioLogs.insert(
      0,
      BleLogEntry(
        ts: _nowTs(),
        kind: BleLogKind.tx,
        text: text,
        bytes: bytes.length,
        payload: List<int>.from(bytes),
      ),
    );
    if (_ioLogs.length > _maxIoLogs) {
      _ioLogs.removeRange(_maxIoLogs, _ioLogs.length);
    }
    _scheduleUiNotify();
  }

  /// 当前平台是否可做外围（本阶段仅 Android）。
  bool get isPlatformSupported => !kIsWeb && Platform.isAndroid;

  static String _normUuid(String id) {
    var s = id.toLowerCase().replaceAll('-', '');
    if (s.length == 4) {
      s = '0000${s}00001000800000805f9b34fb';
    } else if (s.length == 8) {
      s = '${s}00001000800000805f9b34fb';
    }
    return s;
  }

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final done = Completer<void>();
    final prev = _gate;
    _gate = done.future;
    return prev.then((_) => action()).whenComplete(done.complete);
  }

  /// 从 KV 加载配置；缺失或损坏时使用默认心率预设。
  Future<void> loadProfile() async {
    final raw =
        await CacheData().getString(AppKeys.blePeripheralProfileKey);
    if (raw == null || raw.isEmpty) {
      await _applyPresetUnlocked(PeripheralPresetId.heartRate, persist: true);
      _profileLoaded = true;
      return;
    }
    try {
      _profile =
          PeripheralProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      _bindSimulator(PeripheralPreset.parseId(_profile.presetId));
    } catch (_) {
      await _applyPresetUnlocked(PeripheralPresetId.heartRate, persist: true);
    }
    _profileLoaded = true;
    notifyListeners();
  }

  /// 将 [_profile] 持久化到 KV。
  Future<void> saveProfile() async {
    await CacheData().setString(
      AppKeys.blePeripheralProfileKey,
      jsonEncode(_profile.toJson()),
    );
  }

  /// 仅更新广播名并落盘（不替换整份 GATT 配置）。
  Future<void> setDeviceName(String name) async {
    _profile.deviceName = name.trim().isEmpty ? 'SiFliDbg' : name.trim();
    await saveProfile();
    notifyListeners();
  }

  /// 替换配置并立即落盘。
  ///
  /// 广播中会重建模拟器并重启定时器，避免 `_bindSimulator` 把自动发送掐死。
  Future<void> updateProfile(PeripheralProfile next) async {
    final wasAdv = _advertising;
    _profile = next;
    _profileLoaded = true;
    _bindSimulator(PeripheralPreset.parseId(next.presetId));
    await saveProfile();
    if (wasAdv) _startSimulation();
    notifyListeners();
  }

  /// 指定特征是否仍有中心订阅了 notify。
  bool hasNotifySubscribers(String characteristicUuid) {
    final set = _subscribers[_normUuid(characteristicUuid)];
    return set != null && set.isNotEmpty;
  }

  /// 应用内置设备预设（替换 GATT 配置并重建模拟器）。
  Future<void> applyPreset(
    PeripheralPresetId id, {
    bool persist = true,
  }) =>
      _exclusive(() => _applyPresetUnlocked(id, persist: persist));

  Future<void> _applyPresetUnlocked(
    PeripheralPresetId id, {
    bool persist = true,
  }) async {
    final preset = PeripheralPreset.byId(id);
    final wasAdv = _advertising;
    if (wasAdv) await _stopUnlocked();
    _profile = preset.buildProfile();
    _profileLoaded = true;
    _bindSimulator(id);
    if (persist) await saveProfile();
    await AppLog.i(
      'Peripheral',
      'preset=${PeripheralPreset.idName(id)} '
      'services=${_profile.services.map((s) => s.uuid).join(',')}',
    );
    if (wasAdv) await _startUnlocked();
    notifyListeners();
  }

  void _bindSimulator(PeripheralPresetId id) {
    _simTimer?.cancel();
    _simTimer = null;
    _simulator?.dispose();
    _simulator = PeripheralPreset.byId(id).createSimulator();
  }

  /// 申请权限、创建 [PeripheralManager] 并挂接读写/notify 回调。
  ///
  /// 非 Android 或权限不足返回 `false`；已初始化则直接 `true`。
  Future<bool> initialize() {
    _initFuture ??= _initializeOnce();
    return _initFuture!;
  }

  Future<bool> _initializeOnce() async {
    if (!isPlatformSupported) return false;
    if (_initialized) return true;

    final statuses = await [
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.bluetoothScan,
    ].request();
    final ok = statuses.values.every((s) => s.isGranted || s.isLimited);
    if (!ok) {
      _initFuture = null;
      return false;
    }

    if (!_profileLoaded) {
      await loadProfile();
    }

    final manager = PeripheralManager();
    _manager = manager;

    if (manager.state == BluetoothLowEnergyState.unauthorized) {
      await manager.authorize();
    }

    // PeripheralManager 构造后 state 异步变为 poweredOn 并 openGATTServer；
    // 若立刻 start 会误报 unknown。
    await _waitUntilPoweredOn(manager);

    _subs.add(
      manager.characteristicReadRequested.listen((event) async {
        final request = event.request;
        final cfg = _profile.findChar(event.characteristic.uuid.toString());
        final bytes = cfg?.readBytes ?? Uint8List(0);
        final offset = request.offset;
        final sliced =
            offset < bytes.length ? bytes.sublist(offset) : Uint8List(0);
        await manager.respondReadRequestWithValue(request, value: sliced);
      }),
    );

    _subs.add(
      manager.characteristicWriteRequested.listen((event) async {
        final request = event.request;
        final charUuid = event.characteristic.uuid.toString();
        final value = request.value;
        _appendIoRx(value);
        final cfg = _profile.findChar(charUuid);
        final isCustom = PeripheralPreset.parseId(_profile.presetId) ==
            PeripheralPresetId.custom;
        if (cfg != null && !isCustom) {
          // 内置预设：写入同步到应答并回 echo Notify
          cfg.applyNotifyBytes(value);
          unawaited(saveProfile());
          if (cfg.notifiable) {
            try {
              await manager.notifyCharacteristic(
                event.central,
                event.characteristic,
                value: value,
              );
              _appendIoTx(value);
            } catch (_) {
              _appendIoTx(value, ok: false);
            }
          }
        }
        // 自定义：只记 RX，由发送面板手动 / 自动 Notify，不做写入自动回复
        await manager.respondWriteRequest(request);
      }),
    );

    _subs.add(
      manager.characteristicNotifyStateChanged.listen((event) async {
        final key = _normUuid(event.characteristic.uuid.toString());
        final set = _subscribers.putIfAbsent(key, () => <Central>{});
        if (event.state) {
          set.add(event.central);
          final cfg = _profile.findChar(event.characteristic.uuid.toString());
          if (cfg != null && cfg.notifiable) {
            try {
              await manager.notifyCharacteristic(
                event.central,
                event.characteristic,
                value: cfg.notifyBytes,
              );
            } catch (_) {}
          }
        } else {
          set.remove(event.central);
        }
      }),
    );

    _subs.add(
      manager.connectionStateChanged.listen((event) {
        final id = event.central.uuid.toString();
        if (event.state == ConnectionState.connected) {
          _connected[id] = event.central;
        } else {
          _connected.remove(id);
          // 断开后清掉该中心的 notify 订阅
          for (final set in _subscribers.values) {
            set.remove(event.central);
          }
        }
        notifyListeners();
        unawaited(AppLog.i(
          'Peripheral',
          'central=$id ${event.state} count=${_connected.length}',
        ));
      }),
    );

    _initialized = true;
    _rateEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _rateTimer?.cancel();
    _rateTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _rollRateBuckets();
      if (!paused) _scheduleUiNotify();
    });
    return true;
  }

  /// 启动广播前：停掉中心模式扫描与连接，避免双插件抢适配器。
  Future<void> _yieldCentral() async {
    try {
      await BleManager().pauseCentral(disconnect: true);
    } catch (_) {}
  }

  /// 等待适配器进入 [BluetoothLowEnergyState.poweredOn]（含 GATT Server 打开）。
  Future<void> _waitUntilPoweredOn(
    PeripheralManager manager, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (manager.state == BluetoothLowEnergyState.poweredOn) return;

    final done = Completer<void>();
    late final StreamSubscription<BluetoothLowEnergyStateChangedEventArgs> sub;
    sub = manager.stateChanged.listen((event) {
      if (event.state == BluetoothLowEnergyState.poweredOn &&
          !done.isCompleted) {
        done.complete();
      }
    });
    try {
      // 订阅后再读一次，避免竞态漏掉已 poweredOn 的事件
      if (manager.state == BluetoothLowEnergyState.poweredOn) return;
      await done.future.timeout(timeout);
    } on TimeoutException {
      throw StateError(
        '蓝牙未就绪（${manager.state}），请确认系统蓝牙已开启后重试',
      );
    } finally {
      await sub.cancel();
    }
  }

  /// 注册 GATT 服务并开始广播；失败抛出 [UnsupportedError] / [StateError]。
  Future<void> start() => _exclusive(_startUnlocked);

  Future<void> _startUnlocked() async {
    if (!isPlatformSupported) {
      throw UnsupportedError('Peripheral mode is Android-only');
    }
    if (_advertising) return;

    final ready = await initialize();
    if (!ready) throw StateError('BLE advertise permission denied');

    final manager = _manager!;
    await _yieldCentral();
    await _waitUntilPoweredOn(manager);

    // 若上次异常残留，先干净停下
    try {
      await manager.stopAdvertising();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 120));

    await manager.removeAllServices();
    _liveChars.clear();
    _subscribers.clear();

    await AppLog.i(
      'Peripheral',
      'start name=${_profile.deviceName} '
      'preset=${_profile.presetId} '
      'svc=${_profile.services.length}',
    );

    for (final s in _profile.services) {
      final service = _toGattService(s);
      await manager.addService(service);
      await AppLog.i('Peripheral', 'addService ${s.uuid}');
      for (final c in service.characteristics) {
        _liveChars[_normUuid(c.uuid.toString())] = c;
      }
      // 给 Android onServiceAdded 一点喘息，降低连加失败概率
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }

    // 加服务期间循环扫描可能又起来，再压制一次
    await _yieldCentral();
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final name = _profile.deviceName.trim().isEmpty
        ? 'SiFliDbg'
        : _profile.deviceName.trim();
    final advUuids = _profile.advertiseServiceUuids.isNotEmpty
        ? _profile.advertiseServiceUuids
        : _profile.services.map((s) => s.uuid).toList();
    final serviceUuids = [
      for (final u in advUuids) UUID.fromString(u),
    ];

    // bluetooth_low_energy 在 startAdvertising 前会 adapter.setName，并死等
    // ACTION_LOCAL_NAME_CHANGED；名称未变时（尤其 MIUI）会永远不回调。
    await BleAdapterName.nudgeIfSame(name);

    final withName = Advertisement(name: name, serviceUUIDs: serviceUuids);
    try {
      await manager.startAdvertising(withName).timeout(
        const Duration(seconds: 4),
        onTimeout: () => throw TimeoutException('startAdvertising+name'),
      );
    } on TimeoutException {
      await AppLog.w(
        'Peripheral',
        'startAdvertising hung on setName; retry without rename',
      );
      try {
        await manager.stopAdvertising();
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // 无 name 时跳过插件 setName；广播仍带 service UUID
      try {
        await manager
            .startAdvertising(Advertisement(serviceUUIDs: serviceUuids))
            .timeout(
          const Duration(seconds: 8),
          onTimeout: () => throw TimeoutException('startAdvertising'),
        );
      } on TimeoutException {
        throw StateError('启动广播超时：请确认已停止中心扫描后重试');
      }
    }
    await AppLog.i('Peripheral', 'advertising started');
    _advertising = true;
    _startSimulation();
    notifyListeners();
  }

  /// 停止广播并移除全部 GATT 服务。
  Future<void> stop() => _exclusive(_stopUnlocked);

  Future<void> _stopUnlocked() async {
    if (!isPlatformSupported) return;
    _stopSimulation();
    // 等进行中的 notify 收尾，避免停播时 GATT 忙导致卡死
    final deadline = DateTime.now().add(const Duration(milliseconds: 800));
    while (_simTickRunning && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    final manager = _manager;
    if (manager == null) {
      _advertising = false;
      _subscribers.clear();
      _connected.clear();
      notifyListeners();
      return;
    }
    // 先断开已连接中心，再停广播（自定义高频 notify 时尤其必要）
    for (final central in List<Central>.from(_connected.values)) {
      try {
        await manager.disconnect(central).timeout(
          const Duration(milliseconds: 800),
        );
      } catch (_) {}
    }
    _subscribers.clear();
    _connected.clear();
    try {
      await manager.stopAdvertising().timeout(const Duration(seconds: 3));
    } catch (_) {}
    // 避免 “Legacy advertiser should be only disabled on timeout”
    await Future<void>.delayed(const Duration(milliseconds: 150));
    try {
      await manager.removeAllServices().timeout(const Duration(seconds: 2));
    } catch (_) {}
    _liveChars.clear();
    _advertising = false;
    notifyListeners();
  }

  /// 立即向已订阅中心推送一组模拟 notify（键盘按键、鼠标移动等）。
  Future<void> pushSimNotifies(List<SimNotify> items) async {
    for (final item in items) {
      await _pushOne(item.characteristicUuid, item.value);
      // 键盘 keydown/keyup 之间稍作间隔，便于主机识别
      if (items.length > 1) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }
  }

  void _startSimulation() {
    _stopSimulation();
    final sim = _simulator;
    if (sim == null) return;
    sim.reset();
    final interval = sim.interval;
    if (interval == null) return;
    _simTimer = Timer.periodic(interval, (_) {
      unawaited(_onSimTick());
    });
    // 立刻推一拍，订阅方可马上看到数据
    unawaited(_onSimTick());
  }

  void _stopSimulation() {
    _simTimer?.cancel();
    _simTimer = null;
  }

  /// 模拟参数变更后重启定时器（如开关自动键鼠）。
  void restartSimulationTimer() {
    if (!_advertising) return;
    _startSimulation();
  }

  Future<void> _onSimTick() async {
    if (_simTickRunning || !_advertising) return;
    final sim = _simulator;
    if (sim == null) return;
    _simTickRunning = true;
    try {
      final items = sim.tick();
      for (final item in items) {
        if (!_advertising) break;
        await _pushOne(item.characteristicUuid, item.value);
      }
    } finally {
      _simTickRunning = false;
    }
  }

  Future<void> _pushOne(String characteristicUuid, Uint8List value) async {
    final manager = _manager;
    if (manager == null) return;
    final key = _normUuid(characteristicUuid);
    final cfg = _profile.findChar(characteristicUuid);
    final isCustom = PeripheralPreset.parseId(_profile.presetId) ==
        PeripheralPresetId.custom;
    // 自定义：绝不改写 notifyValue/格式（自增只在 simulator 里做）
    if (cfg != null && !isCustom) {
      cfg.applyNotifyBytes(value, alsoRead: true);
    }
    final live = _liveChars[key];
    final subs = _subscribers[key];
    if (live == null || subs == null || subs.isEmpty) return;
    var anyOk = false;
    var anyFail = false;
    for (final central in List<Central>.from(subs)) {
      try {
        await manager
            .notifyCharacteristic(
              central,
              live,
              value: value,
            )
            .timeout(const Duration(milliseconds: 800));
        anyOk = true;
      } catch (_) {
        anyFail = true;
      }
    }
    if (anyOk) {
      _appendIoTx(value);
    } else if (anyFail) {
      _appendIoTx(value, ok: false);
    }
  }

  /// 将配置转为插件 [GATTService]。
  GATTService _toGattService(PeripheralServiceConfig s) {
    return GATTService(
      uuid: UUID.fromString(s.uuid),
      isPrimary: true,
      includedServices: const [],
      characteristics: s.characteristics.map(_toGattChar).toList(),
    );
  }

  /// 按读写/notify 能力创建可变或不可变特征。
  GATTCharacteristic _toGattChar(PeripheralCharConfig c) {
    final props = <GATTCharacteristicProperty>[];
    final perms = <GATTCharacteristicPermission>[];
    if (c.readable) {
      props.add(GATTCharacteristicProperty.read);
      perms.add(GATTCharacteristicPermission.read);
    }
    if (c.writable) {
      props.add(GATTCharacteristicProperty.write);
      props.add(GATTCharacteristicProperty.writeWithoutResponse);
      perms.add(GATTCharacteristicPermission.write);
    }
    if (c.notifiable) {
      props.add(GATTCharacteristicProperty.notify);
    }

    // 有读/写/notify 需求时用 mutable，便于动态应答。
    if (props.isEmpty) {
      return GATTCharacteristic.immutable(
        uuid: UUID.fromString(c.uuid),
        value: c.readBytes,
        descriptors: const [],
      );
    }
    return GATTCharacteristic.mutable(
      uuid: UUID.fromString(c.uuid),
      properties: props,
      permissions: perms,
      descriptors: const [],
    );
  }
}
