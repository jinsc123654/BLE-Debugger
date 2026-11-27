import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/log/app_log.dart';

/// adb / 原生广播触发的 LE Audio ASCS 冒烟测试入口。
///
/// 只覆盖控制面：连接 → 配对 → 发现服务 → ASCS 控制点写
/// Config Codec / QoS / Enable → 读 Sink ASE 状态。
/// 不创建 CIS、不播放音频（App 侧没有 ISO 数据通路）。
///
/// 原生侧 `LeaTestReceiver` 把广播解析成命令，通过 MethodChannel
/// `ble_debugger/lea` 的 `leaCommand` 送入；命令在 Dart 侧串行执行，
/// 避免同一设备 GATT 写并发。
class LeaTestBridge {
  LeaTestBridge._();

  /// 单例。
  static final LeaTestBridge instance = LeaTestBridge._();

  static const MethodChannel _channel = MethodChannel('ble_debugger/lea');
  static const String _tag = 'LEA';
  static const int _ascsServiceUuid = 0x184E;
  static const int _cpUuid = 0x2BC6;
  static const int _sinkAseUuid = 0x2BC4;

  /// Config Codec 默认 Target Latency 字节（可被 `latency` 覆盖）。
  static const int _defaultCfgLatency = 10;

  /// 默认 PHY：0x02 = LE 2M（可被 `phy` 覆盖）。
  static const int _defaultPhy = 0x02;

  /// 默认 Codec Specific Config：48 kHz / 10 ms / 100 B / mono FL。
  static const List<int> _defaultCsc = <int>[
    0x02, 0x01, 0x08,
    0x02, 0x02, 0x01,
    0x05, 0x03, 0x01, 0x00, 0x00, 0x00,
    0x03, 0x04, 0x64, 0x00,
  ];

  /// 默认 Enable Metadata（Streaming Audio Contexts = 0x0006）。
  static const List<int> _defaultMeta = <int>[0x03, 0x02, 0x06, 0x00];

  /// CP 响应等待上限。
  static const Duration _responseTimeout = Duration(seconds: 5);

  final Queue<Map<String, dynamic>> _queue = Queue<Map<String, dynamic>>();

  bool _busy = false;
  bool _initialized = false;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _cp;
  BluetoothCharacteristic? _sinkAse;
  String? _lastAddr;
  List<int>? _lastAseValue;
  bool _cpNotifyReady = false;

  /// 注册 MethodChannel 处理器；重复调用无副作用。
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler(_onMethodCall);
    await _log('bridge initialized');
  }

  Future<dynamic> _onMethodCall(MethodCall call) async {
    if (call.method != 'leaCommand') {
      throw MissingPluginException('Unknown method ${call.method}');
    }
    final args = call.arguments;
    if (args is! Map) {
      unawaited(_log('bad command arguments: $args'));
      return false;
    }
    final command = <String, dynamic>{
      for (final entry in args.entries) entry.key.toString(): entry.value,
    };
    unawaited(_log('rx op=${command['op']} ${_describe(command)}'));
    _enqueue(command);
    return true;
  }

  void _enqueue(Map<String, dynamic> command) {
    _queue.add(command);
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_busy) return;
    _busy = true;
    try {
      while (_queue.isNotEmpty) {
        final command = _queue.removeFirst();
        final op = _asString(command['op'])?.toLowerCase() ?? '';
        try {
          await _dispatch(op, command);
        } catch (error, stack) {
          await _log('op=$op error: $error');
          await AppLog.e(_tag, 'op=$op error', stack);
        }
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _dispatch(String op, Map<String, dynamic> command) {
    switch (op) {
      case 'connect':
        return _connect(command);
      case 'bond':
        return _bond(command);
      case 'discover':
        return _discover(command);
      case 'ase_config':
        return _aseConfig(command);
      case 'ase_qos':
        return _aseQos(command);
      case 'ase_enable':
        return _aseEnable(command);
      case 'read_ase':
        return _readAse(command);
      case 'status':
        return _status(command);
      default:
        return _log('unknown op "$op", ignore');
    }
  }

  // ---------------------------------------------------------------------------
  // 命令实现
  // ---------------------------------------------------------------------------

  Future<void> _connect(Map<String, dynamic> command) async {
    final addr = _asString(command['addr'])?.trim() ?? '';
    if (addr.isEmpty) {
      throw ArgumentError('connect requires addr (--es addr AA:BB:CC:DD:EE:FF)');
    }
    final device = BluetoothDevice.fromId(addr);
    Object? lastError;
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        await _log('connect attempt $attempt/3 addr=$addr');
        final connected = await BleManager().connect(device);
        _device = connected;
        _lastAddr = addr;
        _cp = null;
        _sinkAse = null;
        _cpNotifyReady = false;
        _lastAseValue = null;
        await _log(
          'connect ok addr=$addr id=${connected.remoteId.str} '
          'mtu=${connected.mtuNow}',
        );
        return;
      } catch (error) {
        lastError = error;
        await _log('connect attempt $attempt/3 failed: $error');
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
        }
      }
    }
    throw StateError('connect failed after 3 attempts: $lastError');
  }

  Future<void> _bond(Map<String, dynamic> command) async {
    final device = _resolveDevice(command);
    _requireConnected(device, 'bond');

    var state = await _bondState(device);
    await _log('bond pre state=${state?.name ?? 'unknown'}');
    if (state == BluetoothBondState.bonded) {
      await _log('bond skipped: already bonded');
      return;
    }

    try {
      await _log('createBond start (timeout=90s, confirm the pairing dialog on the phone)');
      await device.createBond(timeout: 90);
      await _log('createBond returned');
    } catch (error) {
      state = await _bondState(device);
      await _log('createBond failed: $error bondState=${state?.name ?? 'unknown'}');
      rethrow;
    }
    state = await _bondState(device);
    await _log('bond done state=${state?.name ?? 'unknown'}');
  }

  Future<void> _discover(Map<String, dynamic> command) async {
    final device = _resolveDevice(command);
    _requireConnected(device, 'discover');

    try {
      await device.clearGattCache();
      await _log('discover: gatt cache cleared');
    } catch (error) {
      await _log('discover: clearGattCache skipped ($error)');
    }

    final services = await BleManager().discoverServices(device);
    await _log('discover ok services=${services.length}');

    _cp = null;
    _sinkAse = null;
    _cpNotifyReady = false;
    final cpUuid = Guid(_cpUuid.toRadixString(16));
    final sinkAseUuid = Guid(_sinkAseUuid.toRadixString(16));
    final ascsUuid = Guid(_ascsServiceUuid.toRadixString(16));
    for (final service in services) {
      final isAscs = service.uuid == ascsUuid;
      final chars = service.characteristics
          .map((c) => c.uuid.str)
          .join(',');
      await _log(
        'service ${service.uuid.str}${isAscs ? ' (ASCS)' : ''} chars=[$chars]',
      );
      if (!isAscs) continue;
      for (final characteristic in service.characteristics) {
        if (characteristic.uuid == cpUuid) {
          _cp = characteristic;
        }
        if (characteristic.uuid == sinkAseUuid) {
          _sinkAse = characteristic;
        }
      }
    }
    // 个别厂商会把 ASCS 特征挂在其它 service 下，做一次兜底匹配。
    if (_cp == null || _sinkAse == null) {
      for (final service in services) {
        if (service.uuid == ascsUuid) continue;
        for (final characteristic in service.characteristics) {
          if (_cp == null && characteristic.uuid == cpUuid) {
            _cp = characteristic;
            await _log(
              'discover: CP matched outside ASCS service ${service.uuid.str}',
            );
          }
          if (_sinkAse == null && characteristic.uuid == sinkAseUuid) {
            _sinkAse = characteristic;
            await _log(
              'discover: Sink ASE matched outside ASCS service ${service.uuid.str}',
            );
          }
        }
      }
    }

    if (_cp == null) {
      await _log('discover: ASCS Control Point 0x2BC6 not found');
    } else {
      await _log('discover: CP 0x2BC6 ready');
    }
    if (_sinkAse == null) {
      await _log('discover: Sink ASE 0x2BC4 not found');
    } else {
      await _log('discover: Sink ASE 0x2BC4 ready');
    }
  }

  Future<void> _aseConfig(Map<String, dynamic> command) async {
    final ase = _byte(_asInt(command['ase'], 1), 'ase');
    final latency = _byte(_asInt(command['latency'], _defaultCfgLatency), 'latency');
    final phy = _byte(_asInt(command['phy'], _defaultPhy), 'phy');
    final csc = _hexBytes(command['cfg']) ?? _defaultCsc;
    if (csc.isEmpty) {
      throw ArgumentError('cfg must not be empty');
    }

    // zblue ASCS Config Codec: op, num_ases, ase_id, target_latency, phy,
    // codec_id(6B), cc_len, csc...
    final packet = <int>[
      0x01,
      0x01,
      ase,
      latency,
      phy,
      0x06,
      0x00,
      0x00,
      0x00,
      0x00,
      csc.length,
      ...csc,
    ];
    await _writeCpAndWait('ase_config', packet, command);
  }

  Future<void> _aseQos(Map<String, dynamic> command) async {
    final ase = _byte(_asInt(command['ase'], 1), 'ase');
    final cig = _byte(_asInt(command['cig'], 0), 'cig');
    final cis = _byte(_asInt(command['cis'], 0), 'cis');
    final interval = _uint(_asInt(command['sdu_interval'], 10000), 0xFFFFFF, 'sdu_interval');
    final maxSdu = _uint(_asInt(command['max_sdu'], 100), 0xFFFF, 'max_sdu');
    final rtn = _byte(_asInt(command['rtn'], 2), 'rtn');
    final latency = _uint(_asInt(command['latency'], 100), 0xFFFF, 'latency');
    final pd = _uint(_asInt(command['pd'], 40000), 0xFFFFFF, 'pd');

    // zblue ASCS QoS: op, num_ases, ase_id, cig_id, cis_id,
    // sdu_interval(LE24), framing, phy, max_sdu(LE16), rtn,
    // max_transport_latency(LE16), presentation_delay(LE24)。
    final packet = <int>[
      0x02,
      0x01,
      ase,
      cig,
      cis,
      interval & 0xFF,
      (interval >> 8) & 0xFF,
      (interval >> 16) & 0xFF,
      0x00,
      _byte(_asInt(command['phy'], _defaultPhy), 'phy'),
      maxSdu & 0xFF,
      (maxSdu >> 8) & 0xFF,
      rtn,
      latency & 0xFF,
      (latency >> 8) & 0xFF,
      pd & 0xFF,
      (pd >> 8) & 0xFF,
      (pd >> 16) & 0xFF,
    ];
    await _writeCpAndWait('ase_qos', packet, command);
  }

  Future<void> _aseEnable(Map<String, dynamic> command) async {
    final ase = _byte(_asInt(command['ase'], 1), 'ase');
    final meta = _hexBytes(command['meta']) ?? _defaultMeta;

    // zblue ASCS Enable: op, num_ases, ase_id, meta_len, metadata...
    final packet = <int>[0x03, 0x01, ase, meta.length, ...meta];
    await _writeCpAndWait('ase_enable', packet, command);
  }

  Future<void> _readAse(Map<String, dynamic> command) async {
    final device = _resolveDevice(command);
    _requireConnected(device, 'read_ase');
    final characteristic = _sinkAse ?? _findCharacteristic(device, _sinkAseUuid);
    if (characteristic == null) {
      throw StateError('Sink ASE 0x2BC4 not found, run op=discover first');
    }
    _sinkAse = characteristic;
    final value = await BleManager().readCharacteristic(characteristic);
    _lastAseValue = value;
    final id = value.isNotEmpty ? value[0] : -1;
    final state = value.length > 1 ? value[1] : -1;
    await _log(
      'read_ase raw=${_hex(value)} id=$id state=$state(${_aseStateName(state)})',
    );
  }

  Future<void> _status(Map<String, dynamic> command) async {
    final device = _device ?? _deviceFromAddr(command);
    final manager = BleManager();
    final connected = device?.isConnected ?? false;
    final bond = device == null ? null : await _bondState(device);

    if (connected && _sinkAse != null) {
      try {
        _lastAseValue = await BleManager().readCharacteristic(_sinkAse!);
      } catch (error) {
        await _log('status: read ASE failed ($error)');
      }
    }

    final ase = _lastAseValue;
    final aseText = ase == null
        ? 'n/a'
        : '${_hex(ase)} id=${ase.isNotEmpty ? ase[0] : -1} '
            'state=${ase.length > 1 ? ase[1] : -1}';
    await _log(
      'status device=${device?.remoteId.str ?? 'none'} connected=$connected '
      'mtu=${connected ? device!.mtuNow : 0} '
      'bond=${bond?.name ?? 'unknown'} enc=${bond == BluetoothBondState.bonded ? 'assumed(bonded)' : 'unknown'} '
      'cp=${_cp != null} sinkAse=${_sinkAse != null} notify=$_cpNotifyReady '
      'ase=$aseText queued=${_queue.length} busy=$_busy '
      'managerConnections=${manager.connectedDevices.map((d) => d.remoteId.str).join('|')}',
    );
  }

  // ---------------------------------------------------------------------------
  // CP 写 / 响应
  // ---------------------------------------------------------------------------

  Future<List<int>?> _writeCpAndWait(
    String label,
    List<int> packet,
    Map<String, dynamic> command,
  ) async {
    final device = _resolveDevice(command);
    _requireConnected(device, label);
    await _ensureCpNotify();

    final cp = _cp!;
    final mtu = device.mtuNow;
    // 23 字节 MTU 的单包载荷只有 20 字节；长报文（如 27 B Config）使用长写。
    final longWrite = mtu < 30;
    final completer = Completer<List<int>>();
    final subscription = cp.onValueReceived.listen((bytes) {
      if (!completer.isCompleted) {
        completer.complete(List<int>.from(bytes));
      }
    });

    try {
      await _log(
        '$label tx=${_hex(packet)} len=${packet.length} mtu=$mtu '
        'longWrite=$longWrite',
      );
      await cp.write(
        packet,
        withoutResponse: false,
        allowLongWrite: longWrite,
      );
      final List<int> response;
      try {
        response = await completer.future.timeout(_responseTimeout);
      } on TimeoutException {
        await _log('$label response timeout (${_responseTimeout.inSeconds}s)');
        return null;
      }
      await _log('$label rx=${_hex(response)} len=${response.length}');
      return response;
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> _ensureCpNotify() async {
    final cp = _cp;
    if (cp == null) {
      throw StateError('ASCS CP 0x2BC6 not found, run op=discover first');
    }
    if (_cpNotifyReady && BleManager().isNotifying(cp)) return;
    final ok = await BleManager().setNotify(cp, true);
    _cpNotifyReady = ok;
    await _log('cp notify=${ok ? 'on' : 'failed'}');
    if (!ok) {
      throw StateError('failed to enable CP notify');
    }
    // 等 CCCD 写完成稳定后再发控制点命令。
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  // ---------------------------------------------------------------------------
  // 设备 / 参数辅助
  // ---------------------------------------------------------------------------

  BluetoothDevice _resolveDevice(Map<String, dynamic> command) {
    final addr = _asString(command['addr'])?.trim();
    if (addr != null && addr.isNotEmpty) {
      final current = _device;
      if (current == null ||
          current.remoteId.str.toLowerCase() != addr.toLowerCase()) {
        _device = BluetoothDevice.fromId(addr);
        _lastAddr = addr;
        _cp = null;
        _sinkAse = null;
        _cpNotifyReady = false;
        _lastAseValue = null;
      }
    }
    final device = _device ?? _deviceFromAddr(command);
    if (device == null) {
      throw StateError('device not selected, run op=connect --es addr ... first');
    }
    return device;
  }

  BluetoothDevice? _deviceFromAddr(Map<String, dynamic> command) {
    final addr = _asString(command['addr'])?.trim() ?? _lastAddr;
    if (addr == null || addr.isEmpty) return null;
    _lastAddr = addr;
    _device ??= BluetoothDevice.fromId(addr);
    return _device;
  }

  void _requireConnected(BluetoothDevice device, String op) {
    if (!device.isConnected) {
      throw StateError('$op requires a connected device, run op=connect first');
    }
  }

  BluetoothCharacteristic? _findCharacteristic(
    BluetoothDevice device,
    int shortUuid,
  ) {
    final target = Guid(shortUuid.toRadixString(16));
    for (final service in device.servicesList) {
      for (final characteristic in service.characteristics) {
        if (characteristic.uuid == target) return characteristic;
      }
    }
    return null;
  }

  Future<BluetoothBondState?> _bondState(BluetoothDevice device) async {
    try {
      return await device.bondState.first.timeout(const Duration(seconds: 5));
    } catch (_) {
      return null;
    }
  }

  Future<void> _log(String message) async {
    await AppLog.i(_tag, message);
    try {
      // 镜像到 Android logcat tag LEA_TEST，便于 adb 侧直接观察。
      await _channel.invokeMethod<void>('log', <String, dynamic>{
        'message': message,
      });
    } catch (_) {
      // 原生通道不可用（单测/其他平台）时只保留 AppLog。
    }
  }

  String _describe(Map<String, dynamic> command) {
    return command.entries
        .where((entry) => entry.key != 'op')
        .map((entry) => '${entry.key}=${entry.value}')
        .join(' ');
  }

  static String _hex(List<int> bytes) {
    return bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join(' ');
  }

  static List<int>? _hexBytes(Object? value) {
    if (value == null) return null;
    var text = value.toString().trim();
    if (text.isEmpty) return null;
    text = text
        .replaceAll(RegExp('0[xX]'), '')
        .replaceAll(RegExp(r'[\s,:;\-]'), '');
    if (text.isEmpty) return null;
    if (text.length.isOdd) {
      throw FormatException('hex string must have even length: $value');
    }
    final bytes = <int>[];
    for (var i = 0; i < text.length; i += 2) {
      final byte = int.tryParse(text.substring(i, i + 2), radix: 16);
      if (byte == null) {
        throw FormatException('invalid hex string: $value');
      }
      bytes.add(byte);
    }
    return bytes;
  }

  static String? _asString(Object? value) {
    if (value == null) return null;
    return value.toString();
  }

  static int _asInt(Object? value, int fallback) {
    if (value == null) return fallback;
    if (value is int) return value;
    if (value is num) return value.toInt();
    final text = value.toString().trim();
    if (text.isEmpty) return fallback;
    if (text.toLowerCase().startsWith('0x')) {
      return int.tryParse(text.substring(2), radix: 16) ?? fallback;
    }
    return int.tryParse(text) ?? fallback;
  }

  static int _byte(int value, String name) {
    if (value < 0 || value > 0xFF) {
      throw RangeError('$name must fit in one byte, got $value');
    }
    return value;
  }

  static int _uint(int value, int max, String name) {
    if (value < 0 || value > max) {
      throw RangeError('$name must be in 0..$max, got $value');
    }
    return value;
  }

  static String _aseStateName(int state) {
    switch (state) {
      case 0x00:
        return 'idle';
      case 0x01:
        return 'codec-configured';
      case 0x02:
        return 'qos-configured';
      case 0x03:
        return 'enabling';
      case 0x04:
        return 'streaming';
      case 0x05:
        return 'disabling';
      case 0x06:
        return 'releasing';
      default:
        return 'unknown';
    }
  }
}
