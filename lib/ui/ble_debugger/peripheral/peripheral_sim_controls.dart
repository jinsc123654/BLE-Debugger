import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_presets.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// 当前预设对应的模拟参数面板。
class PeripheralSimControls extends StatelessWidget {
  /// 创建模拟控制面板。
  const PeripheralSimControls({
    super.key,
    required this.advertising,
    required this.onChanged,
  });

  /// 是否正在广播（影响键鼠手动操作是否可用）。
  final bool advertising;

  /// 参数变更后刷新父页。
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final sim = BlePeripheralManager().simulator;
    if (sim == null) return const SizedBox.shrink();

    if (sim is HeartRateSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimHrControl.tr,
        _sliderRow(
          label: '${LocaleKeys.dbgSimBpm.tr}: ${sim.bpm}',
          value: sim.bpm.toDouble(),
          min: 40,
          max: 200,
          onChanged: (v) {
            sim.bpm = v.round();
            onChanged();
          },
        ),
        LocaleKeys.dbgSimHrHint.tr,
      );
    }
    if (sim is CadenceSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimCadenceControl.tr,
        _sliderRow(
          label: '${LocaleKeys.dbgSimRpm.tr}: ${sim.rpm}',
          value: sim.rpm.toDouble(),
          min: 0,
          max: 160,
          onChanged: (v) {
            sim.rpm = v.round();
            onChanged();
          },
        ),
        LocaleKeys.dbgSimCadenceHint.tr,
      );
    }
    if (sim is RscSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimRscControl.tr,
        Column(
          children: [
            _sliderRow(
              label: '${LocaleKeys.dbgSimSpeed.tr}: ${sim.speedKmh.toStringAsFixed(1)}',
              value: sim.speedKmh,
              min: 1,
              max: 25,
              onChanged: (v) {
                sim.speedKmh = double.parse(v.toStringAsFixed(1));
                onChanged();
              },
            ),
            _sliderRow(
              label: '${LocaleKeys.dbgSimRpm.tr}: ${sim.cadenceRpm}',
              value: sim.cadenceRpm.toDouble(),
              min: 60,
              max: 220,
              onChanged: (v) {
                sim.cadenceRpm = v.round();
                onChanged();
              },
            ),
          ],
        ),
        LocaleKeys.dbgSimRscHint.tr,
      );
    }
    if (sim is CyclingPowerSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimPowerControl.tr,
        _sliderRow(
          label: '${LocaleKeys.dbgSimWatts.tr}: ${sim.watts}',
          value: sim.watts.toDouble(),
          min: 0,
          max: 600,
          onChanged: (v) {
            sim.watts = v.round();
            onChanged();
          },
        ),
        LocaleKeys.dbgSimPowerHint.tr,
      );
    }
    if (sim is ThermometerSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimThermoControl.tr,
        _sliderRow(
          label: '${LocaleKeys.dbgSimCelsius.tr}: ${sim.celsius.toStringAsFixed(1)}',
          value: sim.celsius,
          min: 34,
          max: 42,
          onChanged: (v) {
            sim.celsius = double.parse(v.toStringAsFixed(1));
            onChanged();
          },
        ),
        LocaleKeys.dbgSimThermoHint.tr,
      );
    }
    if (sim is PulseOxSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimSpO2Control.tr,
        Column(
          children: [
            _sliderRow(
              label: 'SpO₂: ${sim.spo2}%',
              value: sim.spo2.toDouble(),
              min: 80,
              max: 100,
              onChanged: (v) {
                sim.spo2 = v.round();
                onChanged();
              },
            ),
            _sliderRow(
              label: '${LocaleKeys.dbgSimBpm.tr}: ${sim.pulse}',
              value: sim.pulse.toDouble(),
              min: 40,
              max: 180,
              onChanged: (v) {
                sim.pulse = v.round();
                onChanged();
              },
            ),
          ],
        ),
        LocaleKeys.dbgSimSpO2Hint.tr,
      );
    }
    if (sim is BloodPressureSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimBpControl.tr,
        Column(
          children: [
            _sliderRow(
              label: 'SYS: ${sim.systolic}',
              value: sim.systolic.toDouble(),
              min: 80,
              max: 180,
              onChanged: (v) {
                sim.systolic = v.round();
                onChanged();
              },
            ),
            _sliderRow(
              label: 'DIA: ${sim.diastolic}',
              value: sim.diastolic.toDouble(),
              min: 40,
              max: 120,
              onChanged: (v) {
                sim.diastolic = v.round();
                onChanged();
              },
            ),
          ],
        ),
        LocaleKeys.dbgSimBpHint.tr,
      );
    }
    if (sim is WeightScaleSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimWeightControl.tr,
        _sliderRow(
          label: '${LocaleKeys.dbgSimKg.tr}: ${sim.kg.toStringAsFixed(1)}',
          value: sim.kg,
          min: 30,
          max: 150,
          onChanged: (v) {
            sim.kg = double.parse(v.toStringAsFixed(1));
            onChanged();
          },
        ),
        LocaleKeys.dbgSimWeightHint.tr,
      );
    }
    if (sim is EnvironmentalSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimEnvControl.tr,
        Column(
          children: [
            _sliderRow(
              label: '${LocaleKeys.dbgSimCelsius.tr}: ${sim.celsius.toStringAsFixed(1)}',
              value: sim.celsius,
              min: -10,
              max: 50,
              onChanged: (v) {
                sim.celsius = double.parse(v.toStringAsFixed(1));
                onChanged();
              },
            ),
            _sliderRow(
              label: '${LocaleKeys.dbgSimHumidity.tr}: ${sim.humidity.toStringAsFixed(0)}%',
              value: sim.humidity,
              min: 0,
              max: 100,
              onChanged: (v) {
                sim.humidity = v.roundToDouble();
                onChanged();
              },
            ),
          ],
        ),
        LocaleKeys.dbgSimEnvHint.tr,
      );
    }
    if (sim is BatterySimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimBattControl.tr,
        Column(
          children: [
            _sliderRow(
              label: '${LocaleKeys.dbgSimBattLevel.tr}: ${sim.level}%',
              value: sim.level.toDouble(),
              min: 1,
              max: 100,
              onChanged: (v) {
                sim.level = v.round();
                onChanged();
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(LocaleKeys.dbgSimBattDrain.tr),
              value: sim.drain,
              onChanged: (v) {
                sim.drain = v;
                onChanged();
              },
            ),
          ],
        ),
        LocaleKeys.dbgSimBattHint.tr,
      );
    }
    if (sim is ProximitySimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimProxControl.tr,
        Text(
          LocaleKeys.dbgSimProxHint.tr,
          style: const TextStyle(
            color: DebuggerTheme.textSecondary,
            fontSize: 12,
          ),
        ),
        null,
      );
    }
    if (sim is KeyboardSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimKeyboardControl.tr,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(LocaleKeys.dbgSimAutoType.tr),
              value: sim.autoType,
              onChanged: (v) {
                sim.autoType = v;
                BlePeripheralManager().restartSimulationTimer();
                onChanged();
              },
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in const [
                  ('A', 0x04),
                  ('B', 0x05),
                  ('C', 0x06),
                  ('1', 0x1E),
                  ('Enter', 0x28),
                  ('Space', 0x2C),
                ])
                  OutlinedButton(
                    onPressed: !advertising
                        ? null
                        : () async {
                            await BlePeripheralManager()
                                .pushSimNotifies(sim.pressKey(e.$2));
                          },
                    child: Text(e.$1),
                  ),
              ],
            ),
          ],
        ),
        LocaleKeys.dbgSimHidHint.tr,
      );
    }
    if (sim is MouseSimulator) {
      return _card(
        context,
        LocaleKeys.dbgSimMouseControl.tr,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(LocaleKeys.dbgSimAutoMove.tr),
              value: sim.autoMove,
              onChanged: (v) {
                sim.autoMove = v;
                BlePeripheralManager().restartSimulationTimer();
                onChanged();
              },
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in [
                  (Icons.arrow_upward, 0, -20),
                  (Icons.arrow_downward, 0, 20),
                  (Icons.arrow_back, -20, 0),
                  (Icons.arrow_forward, 20, 0),
                  (Icons.ads_click, 0, 0),
                ])
                  IconButton.filledTonal(
                    onPressed: !advertising
                        ? null
                        : () async {
                            final items = e.$2 == 0 && e.$3 == 0
                                ? [...sim.move(buttons: 0x01), ...sim.move()]
                                : sim.move(dx: e.$2, dy: e.$3);
                            await BlePeripheralManager()
                                .pushSimNotifies(items);
                          },
                    icon: Icon(e.$1),
                  ),
              ],
            ),
          ],
        ),
        LocaleKeys.dbgSimHidHint.tr,
      );
    }
    return _card(
      context,
      LocaleKeys.dbgSimCustomControl.tr,
      Text(
        LocaleKeys.dbgSimCustomHint.tr,
        style: const TextStyle(
          color: DebuggerTheme.textSecondary,
          fontSize: 12,
        ),
      ),
      null,
    );
  }

  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 110,
          child: Text(label, style: const TextStyle(fontSize: 13)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  Widget _card(
    BuildContext context,
    String title,
    Widget child,
    String? hint,
  ) {
    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: DebuggerTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: DebuggerTheme.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
            const SizedBox(height: 8),
            child,
            if (hint != null) ...[
              const SizedBox(height: 6),
              Text(
                hint,
                style: const TextStyle(
                  color: DebuggerTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
