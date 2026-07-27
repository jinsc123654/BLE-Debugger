import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_presets.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/ble_mode_switch_guard.dart';
import 'package:sifli_companion/ui/ble_debugger/peripheral/peripheral_sim_controls.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// 外围模式一级页：自定义入口 + 按场景分类的设备模拟。
class PeripheralPage extends StatefulWidget {
  /// 创建外围模式页。
  const PeripheralPage({super.key});

  @override
  State<PeripheralPage> createState() => _PeripheralPageState();
}

class _PeripheralPageState extends State<PeripheralPage> {
  final _nameCtrl = TextEditingController();
  PeripheralProfile _profile = PeripheralProfile();
  bool _loading = true;
  bool _advertising = false;
  bool _busy = false;
  String? _error;

  PeripheralPresetId get _presetId =>
      PeripheralPreset.parseId(_profile.presetId);

  @override
  void initState() {
    super.initState();
    BlePeripheralManager().addListener(_onMgr);
    _bootstrap();
  }

  void _onMgr() {
    if (!mounted) return;
    final mgr = BlePeripheralManager();
    setState(() {
      _profile = mgr.profile;
      _advertising = mgr.isAdvertising;
    });
  }

  Future<void> _bootstrap() async {
    final mgr = BlePeripheralManager();
    if (!mgr.isPlatformSupported) {
      setState(() {
        _loading = false;
        _error = LocaleKeys.dbgPeripheralAndroidOnly.tr;
      });
      return;
    }
    await mgr.loadProfile();
    if (!mounted) return;
    setState(() {
      _profile = mgr.profile;
      _nameCtrl.text = _profile.deviceName;
      _advertising = mgr.isAdvertising;
      _loading = false;
    });
  }

  @override
  void dispose() {
    BlePeripheralManager().removeListener(_onMgr);
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _persistName() async {
    await BlePeripheralManager().setDeviceName(_nameCtrl.text);
    _profile = BlePeripheralManager().profile;
  }

  Future<void> _stopAdv() async {
    if (_busy || !_advertising) return;
    final mgr = BlePeripheralManager();
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await mgr.stop();
      if (!mounted) return;
      setState(() {
        _profile = mgr.profile;
        _advertising = mgr.isAdvertising;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectPreset(PeripheralPresetId id) async {
    if (_advertising || _busy) return;
    if (id == PeripheralPresetId.custom) {
      await Get.toNamed(AppRoutes.bleDebuggerPeripheralCustom);
      if (!mounted) return;
      final mgr = BlePeripheralManager();
      setState(() {
        _profile = mgr.profile;
        _nameCtrl.text = _profile.deviceName;
        _advertising = mgr.isAdvertising;
      });
      return;
    }
    setState(() => _busy = true);
    try {
      final mgr = BlePeripheralManager();
      // 预设写入 KV，下次进入自动恢复
      await mgr.applyPreset(id, persist: true);
      if (!mounted) return;
      setState(() {
        _profile = mgr.profile;
        _nameCtrl.text = _profile.deviceName;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openCustom() => _selectPreset(PeripheralPresetId.custom);

  Future<void> _toggleAdv() async {
    if (_busy) return;
    // 广播中：一律停止（含自定义）
    if (_advertising) {
      await _stopAdv();
      return;
    }
    if (_presetId == PeripheralPresetId.custom) {
      await _openCustom();
      return;
    }
    final yielded = await BleModeSwitchGuard.ensureCentralYielded(context);
    if (!yielded || !mounted) return;
    final mgr = BlePeripheralManager();
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await _persistName();
      await mgr.start();
      if (!mounted) return;
      setState(() {
        _profile = mgr.profile;
        _advertising = mgr.isAdvertising;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  IconData _iconFor(PeripheralPresetId id) {
    switch (id) {
      case PeripheralPresetId.heartRate:
        return Icons.favorite_outline;
      case PeripheralPresetId.cadence:
        return Icons.pedal_bike_outlined;
      case PeripheralPresetId.rsc:
        return Icons.directions_run_outlined;
      case PeripheralPresetId.cyclingPower:
        return Icons.bolt_outlined;
      case PeripheralPresetId.thermometer:
        return Icons.thermostat_outlined;
      case PeripheralPresetId.pulseOx:
        return Icons.bloodtype_outlined;
      case PeripheralPresetId.bloodPressure:
        return Icons.monitor_heart_outlined;
      case PeripheralPresetId.weightScale:
        return Icons.monitor_weight_outlined;
      case PeripheralPresetId.environmental:
        return Icons.device_thermostat_outlined;
      case PeripheralPresetId.battery:
        return Icons.battery_charging_full_outlined;
      case PeripheralPresetId.proximity:
        return Icons.notification_important_outlined;
      case PeripheralPresetId.keyboard:
        return Icons.keyboard_outlined;
      case PeripheralPresetId.mouse:
        return Icons.mouse_outlined;
      case PeripheralPresetId.custom:
        return Icons.tune;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCustom = _presetId == PeripheralPresetId.custom;
    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(LocaleKeys.dbgPeripheralTitle.tr),
        actions: [
          if (_advertising)
            TextButton.icon(
              onPressed: _busy ? null : _stopAdv,
              icon: const Icon(Icons.stop_circle_outlined),
              label: Text(LocaleKeys.dbgStopAdvertising.tr),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && !BlePeripheralManager().isPlatformSupported
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!, textAlign: TextAlign.center),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (_advertising) ...[
                      _StopBanner(
                        busy: _busy,
                        onStop: _stopAdv,
                        presetTitle:
                            PeripheralPreset.byId(_presetId).titleKey.tr,
                        connected:
                            BlePeripheralManager().connectedCentralCount,
                      ),
                      const SizedBox(height: 12),
                    ],
                    _CustomEntryTile(
                      selected: isCustom,
                      enabled: !_advertising && !_busy,
                      onTap: _openCustom,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      LocaleKeys.dbgSimPresets.tr,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            color: DebuggerTheme.textPrimary,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      LocaleKeys.dbgSimPresetsHint.tr,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: DebuggerTheme.textSecondary,
                          ),
                    ),
                    const SizedBox(height: 12),
                    for (final group in PeripheralCategoryGroup.all) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 8),
                        child: Text(
                          group.titleKey.tr,
                          style: const TextStyle(
                            color: DebuggerTheme.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        runAlignment: WrapAlignment.center,
                        children: [
                          for (final id in group.presetIds)
                            _PresetChip(
                              selected: _presetId == id,
                              enabled: !_advertising && !_busy,
                              icon: _iconFor(id),
                              title: PeripheralPreset.byId(id).titleKey.tr,
                              subtitle:
                                  PeripheralPreset.byId(id).subtitleKey.tr,
                              onTap: () => _selectPreset(id),
                            ),
                        ],
                      ),
                    ],
                    if (!isCustom) ...[
                      const SizedBox(height: 16),
                      TextField(
                        controller: _nameCtrl,
                        enabled: !_advertising && !_busy,
                        decoration: InputDecoration(
                          labelText: LocaleKeys.dbgDeviceName.tr,
                          border: const OutlineInputBorder(),
                          filled: true,
                          fillColor: Colors.white,
                          helperText: LocaleKeys.dbgSimKvHint.tr,
                        ),
                        onEditingComplete: () {
                          _persistName();
                          FocusScope.of(context).unfocus();
                        },
                        onSubmitted: (_) => _persistName(),
                      ),
                      const SizedBox(height: 8),
                      _StatusBanner(
                        advertising: _advertising,
                        connected:
                            BlePeripheralManager().connectedCentralCount,
                        presetTitle:
                            PeripheralPreset.byId(_presetId).titleKey.tr,
                        serviceCount: _profile.services.length,
                        serviceHint: _profile.advertiseServiceUuids.isNotEmpty
                            ? _profile.advertiseServiceUuids.first
                            : (_profile.services.isNotEmpty
                                ? _profile.services.first.uuid
                                : '-'),
                      ),
                      const SizedBox(height: 12),
                      if (!_advertising)
                        FilledButton.icon(
                          onPressed: _busy ? null : _toggleAdv,
                          icon: _busy
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.sensors),
                          label: Text(LocaleKeys.dbgStartAdvertising.tr),
                        )
                      else
                        FilledButton.icon(
                          onPressed: _busy ? null : _stopAdv,
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                Theme.of(context).colorScheme.error,
                          ),
                          icon: _busy
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.stop),
                          label: Text(LocaleKeys.dbgStopAdvertising.tr),
                        ),
                      const SizedBox(height: 16),
                      PeripheralSimControls(
                        advertising: _advertising,
                        onChanged: () => setState(() {}),
                      ),
                    ] else if (!_advertising) ...[
                      const SizedBox(height: 16),
                      Text(
                        LocaleKeys.dbgSimCustomGoHint.tr,
                        style: const TextStyle(
                          color: DebuggerTheme.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
    );
  }
}

class _StopBanner extends StatelessWidget {
  const _StopBanner({
    required this.busy,
    required this.onStop,
    required this.presetTitle,
    required this.connected,
  });

  final bool busy;
  final VoidCallback onStop;
  final String presetTitle;
  final int connected;

  @override
  Widget build(BuildContext context) {
    final err = Theme.of(context).colorScheme.error;
    return Material(
      color: err.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.sensors, color: err),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                LocaleKeys.dbgSimAdvertisingBanner.trParams({
                  'preset': presetTitle,
                  'c': '$connected',
                }),
                style: TextStyle(color: err, fontWeight: FontWeight.w600),
              ),
            ),
            FilledButton(
              onPressed: busy ? null : onStop,
              style: FilledButton.styleFrom(backgroundColor: err),
              child: Text(LocaleKeys.dbgStopAdvertising.tr),
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomEntryTile extends StatelessWidget {
  const _CustomEntryTile({
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? DebuggerTheme.primary.withValues(alpha: 0.12)
          : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Ink(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? DebuggerTheme.primary : DebuggerTheme.divider,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.tune,
                color: selected
                    ? DebuggerTheme.primary
                    : DebuggerTheme.textSecondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      LocaleKeys.dbgSimCustomTitle.tr,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: DebuggerTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      LocaleKeys.dbgSimCustomEntryHint.tr,
                      style: const TextStyle(
                        fontSize: 12,
                        color: DebuggerTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                color: DebuggerTheme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.selected,
    required this.enabled,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final bool enabled;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg =
        selected ? DebuggerTheme.primary.withValues(alpha: 0.12) : Colors.white;
    final border = selected ? DebuggerTheme.primary : DebuggerTheme.divider;
    // 按屏宽自适应：能放下两列则两列等宽，否则单列居中占满
    final screenW = MediaQuery.sizeOf(context).width;
    const pagePad = 32.0; // ListView padding 16*2
    const gap = 8.0;
    final available = screenW - pagePad;
    final twoCol = available >= 280; // 约两列最小宽度
    final chipW = twoCol ? (available - gap) / 2 : available;

    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(12),
      child: Ink(
        width: chipW,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                icon,
                color: selected
                    ? DebuggerTheme.primary
                    : DebuggerTheme.textSecondary,
              ),
              const SizedBox(height: 8),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: DebuggerTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: DebuggerTheme.textSecondary,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.advertising,
    required this.connected,
    required this.presetTitle,
    required this.serviceCount,
    required this.serviceHint,
  });

  final bool advertising;
  final int connected;
  final String presetTitle;
  final int serviceCount;
  final String serviceHint;

  @override
  Widget build(BuildContext context) {
    final color =
        advertising ? DebuggerTheme.primary : DebuggerTheme.textSecondary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: DebuggerTheme.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            advertising
                ? LocaleKeys.dbgSimStatusOn.tr
                : LocaleKeys.dbgSimStatusOff.tr,
            style: TextStyle(color: color, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            LocaleKeys.dbgSimStatusDetail.trParams({
              'preset': presetTitle,
              'n': '$serviceCount',
              'uuid': serviceHint,
              'c': '$connected',
            }),
            style: const TextStyle(
              color: DebuggerTheme.textSecondary,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}
