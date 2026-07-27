import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_uuids.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';

/// 外围预设类型。
enum PeripheralPresetId {
  custom,
  heartRate,
  cadence,
  rsc,
  cyclingPower,
  thermometer,
  pulseOx,
  bloodPressure,
  weightScale,
  environmental,
  battery,
  proximity,
  keyboard,
  mouse,
}

/// 使用场景分类。
enum PeripheralCategory {
  /// 运动骑行。
  sport,

  /// 健康体征。
  health,

  /// 人机输入。
  input,

  /// 传感 / 找物。
  sensor,
}

/// 一次 notify 投递。
class SimNotify {
  /// 创建 notify 投递。
  const SimNotify(this.characteristicUuid, this.value);

  /// 目标特征 UUID。
  final String characteristicUuid;

  /// 载荷。
  final Uint8List value;
}

/// 设备行为模拟器：定时/按需产生 GATT notify 数据。
abstract class PeripheralSimulator extends ChangeNotifier {
  /// 定时周期；`null` 表示不自动 tick（仅手动触发）。
  Duration? get interval => const Duration(seconds: 1);

  /// 定时回调；返回本拍要推送的 notify 列表。
  List<SimNotify> tick() => const [];

  /// 重置内部计数（开始广播时调用）。
  void reset() {}
}

/// 将字节转为无空格大写 Hex。
String peripheralBytesToHex(Uint8List bytes) => bytes
    .map((b) => b.toRadixString(16).padLeft(2, '0'))
    .join()
    .toUpperCase();

String _asciiHex(String s) =>
    peripheralBytesToHex(Uint8List.fromList(s.codeUnits));

/// IEEE-11073 32-bit FLOAT（小端：24-bit mantissa + 8-bit exponent）。
Uint8List _ieee11073Float(double value, {int exponent = -1}) {
  final mantissa = (value * math.pow(10, -exponent)).round();
  return Uint8List.fromList([
    mantissa & 0xFF,
    (mantissa >> 8) & 0xFF,
    (mantissa >> 16) & 0xFF,
    exponent & 0xFF,
  ]);
}

/// IEEE-11073 16-bit SFLOAT。
Uint8List _ieee11073Sfloat(double value, {int exponent = -1}) {
  final mantissa = (value * math.pow(10, -exponent)).round() & 0x0FFF;
  final raw = (exponent & 0xF) << 12 | mantissa;
  return Uint8List.fromList([raw & 0xFF, (raw >> 8) & 0xFF]);
}

PeripheralCharConfig _ro(String uuid, String hex) => PeripheralCharConfig(
      uuid: uuid,
      readable: true,
      writable: false,
      notifiable: false,
      valueHex: hex,
    );

PeripheralCharConfig _notify(String uuid, {String hex = '00'}) =>
    PeripheralCharConfig(
      uuid: uuid,
      readable: true,
      writable: false,
      notifiable: true,
      valueHex: hex,
    );

PeripheralCharConfig _rw(String uuid, {String hex = '00'}) =>
    PeripheralCharConfig(
      uuid: uuid,
      readable: true,
      writable: true,
      notifiable: false,
      valueHex: hex,
    );

PeripheralCharConfig _indicate(String uuid, {String hex = '00'}) =>
    PeripheralCharConfig(
      uuid: uuid,
      readable: true,
      writable: false,
      notifiable: true, // 插件侧用 notify 近似 indicate
      valueHex: hex,
    );

PeripheralServiceConfig _battery({int level = 95}) => PeripheralServiceConfig(
      uuid: PeripheralUuids.battery,
      characteristics: [
        _notify(
          PeripheralUuids.batteryLevel,
          hex: level.toRadixString(16).padLeft(2, '0').toUpperCase(),
        ),
      ],
    );

PeripheralServiceConfig _dis({
  String manufacturer = 'SiFli',
  String model = 'BLE-Sim',
}) =>
    PeripheralServiceConfig(
      uuid: PeripheralUuids.deviceInfo,
      characteristics: [
        _ro(PeripheralUuids.manufacturerName, _asciiHex(manufacturer)),
        _ro(PeripheralUuids.modelNumber, _asciiHex(model)),
      ],
    );

/// 场景分类元数据。
class PeripheralCategoryGroup {
  /// 创建分类。
  const PeripheralCategoryGroup({
    required this.category,
    required this.titleKey,
    required this.presetIds,
  });

  final PeripheralCategory category;
  final String titleKey;
  final List<PeripheralPresetId> presetIds;

  /// 一级页展示的分类（不含自定义）。
  static const List<PeripheralCategoryGroup> all = [
    PeripheralCategoryGroup(
      category: PeripheralCategory.sport,
      titleKey: LocaleKeys.dbgSimCatSport,
      presetIds: [
        PeripheralPresetId.heartRate,
        PeripheralPresetId.cadence,
        PeripheralPresetId.rsc,
        PeripheralPresetId.cyclingPower,
      ],
    ),
    PeripheralCategoryGroup(
      category: PeripheralCategory.health,
      titleKey: LocaleKeys.dbgSimCatHealth,
      presetIds: [
        PeripheralPresetId.thermometer,
        PeripheralPresetId.pulseOx,
        PeripheralPresetId.bloodPressure,
        PeripheralPresetId.weightScale,
      ],
    ),
    PeripheralCategoryGroup(
      category: PeripheralCategory.input,
      titleKey: LocaleKeys.dbgSimCatInput,
      presetIds: [
        PeripheralPresetId.keyboard,
        PeripheralPresetId.mouse,
      ],
    ),
    PeripheralCategoryGroup(
      category: PeripheralCategory.sensor,
      titleKey: LocaleKeys.dbgSimCatSensor,
      presetIds: [
        PeripheralPresetId.environmental,
        PeripheralPresetId.battery,
        PeripheralPresetId.proximity,
      ],
    ),
  ];
}

/// 预设元数据 + 配置/模拟器工厂。
class PeripheralPreset {
  /// 创建预设描述。
  const PeripheralPreset({
    required this.id,
    required this.titleKey,
    required this.subtitleKey,
  });

  final PeripheralPresetId id;
  final String titleKey;
  final String subtitleKey;

  /// 自定义入口（一级页置顶，进二级设置）。
  static const custom = PeripheralPreset(
    id: PeripheralPresetId.custom,
    titleKey: LocaleKeys.dbgSimCustomTitle,
    subtitleKey: LocaleKeys.dbgSimCustomSub,
  );

  /// 全部内置预设（含自定义）。
  static const List<PeripheralPreset> all = [
    custom,
    PeripheralPreset(
      id: PeripheralPresetId.heartRate,
      titleKey: LocaleKeys.dbgSimHrTitle,
      subtitleKey: LocaleKeys.dbgSimHrSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.cadence,
      titleKey: LocaleKeys.dbgSimCadenceTitle,
      subtitleKey: LocaleKeys.dbgSimCadenceSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.rsc,
      titleKey: LocaleKeys.dbgSimRscTitle,
      subtitleKey: LocaleKeys.dbgSimRscSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.cyclingPower,
      titleKey: LocaleKeys.dbgSimPowerTitle,
      subtitleKey: LocaleKeys.dbgSimPowerSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.thermometer,
      titleKey: LocaleKeys.dbgSimThermoTitle,
      subtitleKey: LocaleKeys.dbgSimThermoSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.pulseOx,
      titleKey: LocaleKeys.dbgSimSpO2Title,
      subtitleKey: LocaleKeys.dbgSimSpO2Sub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.bloodPressure,
      titleKey: LocaleKeys.dbgSimBpTitle,
      subtitleKey: LocaleKeys.dbgSimBpSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.weightScale,
      titleKey: LocaleKeys.dbgSimWeightTitle,
      subtitleKey: LocaleKeys.dbgSimWeightSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.environmental,
      titleKey: LocaleKeys.dbgSimEnvTitle,
      subtitleKey: LocaleKeys.dbgSimEnvSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.battery,
      titleKey: LocaleKeys.dbgSimBattTitle,
      subtitleKey: LocaleKeys.dbgSimBattSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.proximity,
      titleKey: LocaleKeys.dbgSimProxTitle,
      subtitleKey: LocaleKeys.dbgSimProxSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.keyboard,
      titleKey: LocaleKeys.dbgSimKeyboardTitle,
      subtitleKey: LocaleKeys.dbgSimKeyboardSub,
    ),
    PeripheralPreset(
      id: PeripheralPresetId.mouse,
      titleKey: LocaleKeys.dbgSimMouseTitle,
      subtitleKey: LocaleKeys.dbgSimMouseSub,
    ),
  ];

  static PeripheralPreset byId(PeripheralPresetId id) =>
      all.firstWhere((e) => e.id == id, orElse: () => custom);

  static PeripheralPresetId parseId(String? raw) {
    switch (raw) {
      case 'heartRate':
      case 'heart_rate':
        return PeripheralPresetId.heartRate;
      case 'cadence':
        return PeripheralPresetId.cadence;
      case 'rsc':
        return PeripheralPresetId.rsc;
      case 'cycling_power':
      case 'cyclingPower':
        return PeripheralPresetId.cyclingPower;
      case 'thermometer':
        return PeripheralPresetId.thermometer;
      case 'pulse_ox':
      case 'pulseOx':
        return PeripheralPresetId.pulseOx;
      case 'blood_pressure':
      case 'bloodPressure':
        return PeripheralPresetId.bloodPressure;
      case 'weight_scale':
      case 'weightScale':
        return PeripheralPresetId.weightScale;
      case 'environmental':
        return PeripheralPresetId.environmental;
      case 'battery':
        return PeripheralPresetId.battery;
      case 'proximity':
        return PeripheralPresetId.proximity;
      case 'keyboard':
        return PeripheralPresetId.keyboard;
      case 'mouse':
        return PeripheralPresetId.mouse;
      case 'custom':
      default:
        return PeripheralPresetId.custom;
    }
  }

  static String idName(PeripheralPresetId id) {
    switch (id) {
      case PeripheralPresetId.heartRate:
        return 'heart_rate';
      case PeripheralPresetId.cadence:
        return 'cadence';
      case PeripheralPresetId.rsc:
        return 'rsc';
      case PeripheralPresetId.cyclingPower:
        return 'cycling_power';
      case PeripheralPresetId.thermometer:
        return 'thermometer';
      case PeripheralPresetId.pulseOx:
        return 'pulse_ox';
      case PeripheralPresetId.bloodPressure:
        return 'blood_pressure';
      case PeripheralPresetId.weightScale:
        return 'weight_scale';
      case PeripheralPresetId.environmental:
        return 'environmental';
      case PeripheralPresetId.battery:
        return 'battery';
      case PeripheralPresetId.proximity:
        return 'proximity';
      case PeripheralPresetId.keyboard:
        return 'keyboard';
      case PeripheralPresetId.mouse:
        return 'mouse';
      case PeripheralPresetId.custom:
        return 'custom';
    }
  }

  /// 构建该预设的 GATT 配置。
  PeripheralProfile buildProfile() {
    switch (id) {
      case PeripheralPresetId.heartRate:
        return PeripheralProfile(
          deviceName: 'BLE-HR',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.heartRate],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.heartRate,
              characteristics: [
                _notify(PeripheralUuids.heartRateMeasurement, hex: '0060'),
                _ro(PeripheralUuids.bodySensorLocation, '01'),
                _rw(PeripheralUuids.heartRateControlPoint, hex: '01'),
              ],
            ),
            _battery(),
            _dis(model: 'HR-Sim'),
          ],
        );
      case PeripheralPresetId.cadence:
        return PeripheralProfile(
          deviceName: 'BLE-Cadence',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.cyclingSpeedCadence],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.cyclingSpeedCadence,
              characteristics: [
                _notify(PeripheralUuids.cscMeasurement, hex: '0200000000'),
                _ro(PeripheralUuids.cscFeature, '0200'),
                _ro(PeripheralUuids.sensorLocation, '05'),
              ],
            ),
            _battery(),
            _dis(model: 'Cadence-Sim'),
          ],
        );
      case PeripheralPresetId.rsc:
        return PeripheralProfile(
          deviceName: 'BLE-RSC',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.runningSpeedCadence],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.runningSpeedCadence,
              characteristics: [
                _notify(PeripheralUuids.rscMeasurement, hex: '03000000'),
                _ro(PeripheralUuids.rscFeature, '0300'),
              ],
            ),
            _battery(),
            _dis(model: 'RSC-Sim'),
          ],
        );
      case PeripheralPresetId.cyclingPower:
        return PeripheralProfile(
          deviceName: 'BLE-Power',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.cyclingPower],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.cyclingPower,
              characteristics: [
                _notify(PeripheralUuids.cyclingPowerMeasurement, hex: '00000000'),
                _ro(PeripheralUuids.cyclingPowerFeature, '00000000'),
              ],
            ),
            _battery(),
            _dis(model: 'Power-Sim'),
          ],
        );
      case PeripheralPresetId.thermometer:
        return PeripheralProfile(
          deviceName: 'BLE-Thermo',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.healthThermometer],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.healthThermometer,
              characteristics: [
                _indicate(PeripheralUuids.temperatureMeasurement),
                _ro(PeripheralUuids.temperatureType, '02'), // Body
              ],
            ),
            _battery(),
            _dis(model: 'Thermo-Sim'),
          ],
        );
      case PeripheralPresetId.pulseOx:
        return PeripheralProfile(
          deviceName: 'BLE-SpO2',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.pulseOximeter],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.pulseOximeter,
              characteristics: [
                _indicate(PeripheralUuids.plxSpotCheck),
                _ro(PeripheralUuids.plxFeatures, '000000'),
              ],
            ),
            _battery(),
            _dis(model: 'SpO2-Sim'),
          ],
        );
      case PeripheralPresetId.bloodPressure:
        return PeripheralProfile(
          deviceName: 'BLE-BP',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.bloodPressure],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.bloodPressure,
              characteristics: [
                _indicate(PeripheralUuids.bloodPressureMeasurement),
                _ro(PeripheralUuids.bloodPressureFeature, '0000'),
              ],
            ),
            _battery(),
            _dis(model: 'BP-Sim'),
          ],
        );
      case PeripheralPresetId.weightScale:
        return PeripheralProfile(
          deviceName: 'BLE-Weight',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.weightScale],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.weightScale,
              characteristics: [
                _indicate(PeripheralUuids.weightMeasurement),
                _ro(PeripheralUuids.weightScaleFeature, '0000'),
              ],
            ),
            _battery(),
            _dis(model: 'Weight-Sim'),
          ],
        );
      case PeripheralPresetId.environmental:
        return PeripheralProfile(
          deviceName: 'BLE-Env',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.environmentalSensing],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.environmentalSensing,
              characteristics: [
                _notify(PeripheralUuids.temperatureCelsius, hex: '0A09'),
                _notify(PeripheralUuids.humidity, hex: '1027'),
              ],
            ),
            _battery(),
            _dis(model: 'Env-Sim'),
          ],
        );
      case PeripheralPresetId.battery:
        return PeripheralProfile(
          deviceName: 'BLE-Battery',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.battery],
          services: [
            _battery(level: 82),
            _dis(model: 'Battery-Sim'),
          ],
        );
      case PeripheralPresetId.proximity:
        return PeripheralProfile(
          deviceName: 'BLE-FindMe',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.immediateAlert],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.immediateAlert,
              characteristics: [
                PeripheralCharConfig(
                  uuid: PeripheralUuids.alertLevel,
                  readable: false,
                  writable: true,
                  notifiable: false,
                  valueHex: '00',
                ),
              ],
            ),
            PeripheralServiceConfig(
              uuid: PeripheralUuids.linkLoss,
              characteristics: [
                _rw(PeripheralUuids.alertLevel, hex: '01'),
              ],
            ),
            PeripheralServiceConfig(
              uuid: PeripheralUuids.txPower,
              characteristics: [
                _ro(PeripheralUuids.txPowerLevel, 'F6'), // -10 dBm
              ],
            ),
            _battery(),
            _dis(model: 'FindMe-Sim'),
          ],
        );
      case PeripheralPresetId.keyboard:
        return PeripheralProfile(
          deviceName: 'BLE-Keyboard',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.hid],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.hid,
              characteristics: [
                _ro(PeripheralUuids.protocolMode, '01'),
                _ro(PeripheralUuids.hidInformation, '11010000'),
                _ro(PeripheralUuids.reportMap, _keyboardReportMapHex),
                _rw(PeripheralUuids.hidControlPoint, hex: '00'),
                _notify(PeripheralUuids.report, hex: '0000000000000000'),
                _notify(
                  PeripheralUuids.bootKeyboardInput,
                  hex: '0000000000000000',
                ),
                _rw(PeripheralUuids.bootKeyboardOutput, hex: '00'),
              ],
            ),
            _battery(level: 88),
            _dis(model: 'Keyboard-Sim'),
          ],
        );
      case PeripheralPresetId.mouse:
        return PeripheralProfile(
          deviceName: 'BLE-Mouse',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.hid],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.hid,
              characteristics: [
                _ro(PeripheralUuids.protocolMode, '01'),
                _ro(PeripheralUuids.hidInformation, '11010000'),
                _ro(PeripheralUuids.reportMap, _mouseReportMapHex),
                _rw(PeripheralUuids.hidControlPoint, hex: '00'),
                _notify(PeripheralUuids.report, hex: '000000'),
                _notify(PeripheralUuids.bootMouseInput, hex: '000000'),
              ],
            ),
            _battery(level: 76),
            _dis(model: 'Mouse-Sim'),
          ],
        );
      case PeripheralPresetId.custom:
        return PeripheralProfile(
          deviceName: 'BLE-Custom',
          presetId: idName(id),
          advertiseServiceUuids: [PeripheralUuids.custom],
          services: [
            PeripheralServiceConfig(
              uuid: PeripheralUuids.custom,
              characteristics: [
                PeripheralCharConfig(
                  uuid: PeripheralUuids.customChar,
                  readValue: 'Hello',
                  readFormat: 'ascii',
                  notifyValue: 'Notify',
                  notifyFormat: 'ascii',
                ),
              ],
            ),
          ],
        );
    }
  }

  /// 创建对应行为模拟器。
  PeripheralSimulator createSimulator() {
    switch (id) {
      case PeripheralPresetId.heartRate:
        return HeartRateSimulator();
      case PeripheralPresetId.cadence:
        return CadenceSimulator();
      case PeripheralPresetId.rsc:
        return RscSimulator();
      case PeripheralPresetId.cyclingPower:
        return CyclingPowerSimulator();
      case PeripheralPresetId.thermometer:
        return ThermometerSimulator();
      case PeripheralPresetId.pulseOx:
        return PulseOxSimulator();
      case PeripheralPresetId.bloodPressure:
        return BloodPressureSimulator();
      case PeripheralPresetId.weightScale:
        return WeightScaleSimulator();
      case PeripheralPresetId.environmental:
        return EnvironmentalSimulator();
      case PeripheralPresetId.battery:
        return BatterySimulator();
      case PeripheralPresetId.proximity:
        return ProximitySimulator();
      case PeripheralPresetId.keyboard:
        return KeyboardSimulator();
      case PeripheralPresetId.mouse:
        return MouseSimulator();
      case PeripheralPresetId.custom:
        return CustomEchoSimulator();
    }
  }
}

const _keyboardReportMapHex =
    '05010906A101050719E029E71500250175019508810295017508810395067508150025650507190029658100C0';

const _mouseReportMapHex =
    '05010902A1010901A1000509190129031500250195037501810295017505810105010930093109381581257F750895038106C0C0';

class HeartRateSimulator extends PeripheralSimulator {
  int bpm = 72;
  int _phase = 0;

  @override
  void reset() => _phase = 0;

  @override
  List<SimNotify> tick() {
    _phase = (_phase + 1) % 20;
    final wobble = ((_phase < 10) ? _phase : 20 - _phase) - 5;
    final v = (bpm + wobble).clamp(40, 220);
    return [
      SimNotify(
        PeripheralUuids.heartRateMeasurement,
        Uint8List.fromList([0x00, v]),
      ),
    ];
  }
}

class CadenceSimulator extends PeripheralSimulator {
  int rpm = 80;
  int _crankRevs = 0;
  int _eventTime = 0;
  double _crankAccum = 0;

  @override
  void reset() {
    _crankRevs = 0;
    _eventTime = 0;
    _crankAccum = 0;
  }

  @override
  List<SimNotify> tick() {
    final safeRpm = rpm.clamp(0, 220);
    _crankAccum += safeRpm / 60.0;
    final whole = _crankAccum.floor();
    if (whole > 0) {
      _crankAccum -= whole;
      _crankRevs = (_crankRevs + whole) & 0xFFFF;
      _eventTime = (_eventTime + 1024) & 0xFFFF;
    } else if (safeRpm > 0) {
      _eventTime = (_eventTime + 1024) & 0xFFFF;
    }
    return [
      SimNotify(
        PeripheralUuids.cscMeasurement,
        Uint8List.fromList([
          0x02,
          _crankRevs & 0xFF,
          (_crankRevs >> 8) & 0xFF,
          _eventTime & 0xFF,
          (_eventTime >> 8) & 0xFF,
        ]),
      ),
    ];
  }
}

class RscSimulator extends PeripheralSimulator {
  /// 时速 km/h。
  double speedKmh = 10;
  int cadenceRpm = 160;

  @override
  List<SimNotify> tick() {
    // Instantaneous Speed unit: 1/256 m/s
    final mps = speedKmh / 3.6;
    final speedRaw = (mps * 256).round().clamp(0, 0xFFFF);
    final flags = 0x03; // speed + cadence present
    return [
      SimNotify(
        PeripheralUuids.rscMeasurement,
        Uint8List.fromList([
          flags,
          speedRaw & 0xFF,
          (speedRaw >> 8) & 0xFF,
          cadenceRpm.clamp(0, 255),
        ]),
      ),
    ];
  }
}

class CyclingPowerSimulator extends PeripheralSimulator {
  int watts = 180;

  @override
  List<SimNotify> tick() {
    final w = watts.clamp(0, 2000);
    return [
      SimNotify(
        PeripheralUuids.cyclingPowerMeasurement,
        Uint8List.fromList([
          0x00,
          0x00, // flags
          w & 0xFF,
          (w >> 8) & 0xFF, // int16 power LE
        ]),
      ),
    ];
  }
}

class ThermometerSimulator extends PeripheralSimulator {
  double celsius = 36.6;

  @override
  Duration? get interval => const Duration(seconds: 2);

  @override
  List<SimNotify> tick() {
    final temp = _ieee11073Float(celsius, exponent: -1);
    return [
      SimNotify(
        PeripheralUuids.temperatureMeasurement,
        Uint8List.fromList([0x00, ...temp]),
      ),
    ];
  }
}

class PulseOxSimulator extends PeripheralSimulator {
  int spo2 = 98;
  int pulse = 72;

  @override
  Duration? get interval => const Duration(seconds: 2);

  @override
  List<SimNotify> tick() {
    // Spot-check: flags + SpO2 SFLOAT + Pulse SFLOAT (simplified)
    return [
      SimNotify(
        PeripheralUuids.plxSpotCheck,
        Uint8List.fromList([
          0x00,
          ..._ieee11073Sfloat(spo2.toDouble(), exponent: 0),
          ..._ieee11073Sfloat(pulse.toDouble(), exponent: 0),
        ]),
      ),
    ];
  }
}

class BloodPressureSimulator extends PeripheralSimulator {
  int systolic = 120;
  int diastolic = 80;

  @override
  Duration? get interval => const Duration(seconds: 3);

  @override
  List<SimNotify> tick() {
    final mean = ((systolic + 2 * diastolic) / 3).round();
    return [
      SimNotify(
        PeripheralUuids.bloodPressureMeasurement,
        Uint8List.fromList([
          0x00, // mmHg, no timestamp
          ..._ieee11073Sfloat(systolic.toDouble(), exponent: 0),
          ..._ieee11073Sfloat(diastolic.toDouble(), exponent: 0),
          ..._ieee11073Sfloat(mean.toDouble(), exponent: 0),
        ]),
      ),
    ];
  }
}

class WeightScaleSimulator extends PeripheralSimulator {
  double kg = 65.5;

  @override
  Duration? get interval => const Duration(seconds: 3);

  @override
  List<SimNotify> tick() {
    // flags bit0=0 → kg; weight SFLOAT with exponent -1 (0.1 kg)
    return [
      SimNotify(
        PeripheralUuids.weightMeasurement,
        Uint8List.fromList([
          0x00,
          ..._ieee11073Sfloat(kg, exponent: -1),
        ]),
      ),
    ];
  }
}

class EnvironmentalSimulator extends PeripheralSimulator {
  double celsius = 23.5;
  double humidity = 55;

  @override
  List<SimNotify> tick() {
    final t = (celsius * 100).round(); // 0.01°C
    final h = (humidity * 100).round(); // 0.01%
    return [
      SimNotify(
        PeripheralUuids.temperatureCelsius,
        Uint8List.fromList([t & 0xFF, (t >> 8) & 0xFF]),
      ),
      SimNotify(
        PeripheralUuids.humidity,
        Uint8List.fromList([h & 0xFF, (h >> 8) & 0xFF]),
      ),
    ];
  }
}

class BatterySimulator extends PeripheralSimulator {
  int level = 82;
  bool drain = true;

  @override
  Duration? get interval => const Duration(seconds: 5);

  @override
  List<SimNotify> tick() {
    if (drain && level > 5) level -= 1;
    return [
      SimNotify(
        PeripheralUuids.batteryLevel,
        Uint8List.fromList([level.clamp(0, 100)]),
      ),
    ];
  }
}

/// 寻物/防丢：无自动 notify，靠主机写 Alert Level。
class ProximitySimulator extends PeripheralSimulator {
  @override
  Duration? get interval => null;
}

class KeyboardSimulator extends PeripheralSimulator {
  bool autoType = false;
  int autoHidKey = 0x04;
  int _autoPhase = 0;

  @override
  Duration? get interval =>
      autoType ? const Duration(milliseconds: 800) : null;

  @override
  void reset() => _autoPhase = 0;

  List<SimNotify> pressKey(int hidUsage, {int modifier = 0}) {
    final down = Uint8List(8);
    down[0] = modifier & 0xFF;
    down[2] = hidUsage & 0xFF;
    final up = Uint8List(8);
    return [
      SimNotify(PeripheralUuids.report, down),
      SimNotify(PeripheralUuids.bootKeyboardInput, down),
      SimNotify(PeripheralUuids.report, up),
      SimNotify(PeripheralUuids.bootKeyboardInput, up),
    ];
  }

  @override
  List<SimNotify> tick() {
    if (!autoType) return const [];
    _autoPhase++;
    if (_autoPhase.isOdd) {
      final down = Uint8List(8)..[2] = autoHidKey & 0xFF;
      return [
        SimNotify(PeripheralUuids.report, down),
        SimNotify(PeripheralUuids.bootKeyboardInput, down),
      ];
    }
    final up = Uint8List(8);
    return [
      SimNotify(PeripheralUuids.report, up),
      SimNotify(PeripheralUuids.bootKeyboardInput, up),
    ];
  }
}

class MouseSimulator extends PeripheralSimulator {
  bool autoMove = false;
  int stepX = 8;
  int stepY = 0;
  int _dir = 1;

  @override
  Duration? get interval =>
      autoMove ? const Duration(milliseconds: 100) : null;

  @override
  void reset() => _dir = 1;

  List<SimNotify> move({
    int buttons = 0,
    int dx = 0,
    int dy = 0,
    int wheel = 0,
  }) {
    int s8(int v) => v.clamp(-127, 127) & 0xFF;
    final report = Uint8List.fromList([
      buttons & 0x07,
      s8(dx),
      s8(dy),
      s8(wheel),
    ]);
    final boot = Uint8List.fromList([buttons & 0x07, s8(dx), s8(dy)]);
    return [
      SimNotify(PeripheralUuids.report, report),
      SimNotify(PeripheralUuids.bootMouseInput, boot),
    ];
  }

  @override
  List<SimNotify> tick() {
    if (!autoMove) return const [];
    final dx = stepX * _dir;
    if (stepX != 0) _dir = -_dir;
    return move(dx: dx, dy: stepY);
  }
}

class CustomEchoSimulator extends PeripheralSimulator {
  final Map<String, DateTime> _lastSent = {};
  int _incSaveCounter = 0;

  Iterable<PeripheralCharConfig> get _autoChars => BlePeripheralManager()
      .profile
      .services
      .expand((s) => s.characteristics)
      .where((c) => c.notifiable && c.notifyAuto);

  @override
  Duration? get interval {
    if (_autoChars.isEmpty) return null;
    // 按最短用户间隔轮询，下限 50ms，避免无意义的过密空转
    var minMs = 1000;
    for (final c in _autoChars) {
      final ms = c.notifyIntervalMs.clamp(50, 60000);
      if (ms < minMs) minMs = ms;
    }
    return Duration(milliseconds: minMs.clamp(50, 1000));
  }

  @override
  void reset() {
    _lastSent.clear();
    _incSaveCounter = 0;
  }

  @override
  List<SimNotify> tick() {
    final mgr = BlePeripheralManager();
    final now = DateTime.now();
    final out = <SimNotify>[];
    var bumped = false;
    for (final c in _autoChars) {
      // 无人订阅时不发送、不自增，避免空跑改坏载荷并拖死停播
      if (!mgr.hasNotifySubscribers(c.uuid)) continue;
      final ms = c.notifyIntervalMs.clamp(50, 60000);
      final last = _lastSent[c.uuid];
      if (last != null &&
          now.difference(last) < Duration(milliseconds: ms)) {
        continue;
      }
      _lastSent[c.uuid] = now;
      out.add(SimNotify(c.uuid, Uint8List.fromList(c.notifyBytes)));
      if (c.notifyAutoInc) {
        c.bumpNotifyValue();
        bumped = true;
      }
    }
    if (bumped) {
      _incSaveCounter++;
      if (_incSaveCounter % 10 == 0) {
        unawaited(mgr.saveProfile());
      }
    }
    return out;
  }
}
