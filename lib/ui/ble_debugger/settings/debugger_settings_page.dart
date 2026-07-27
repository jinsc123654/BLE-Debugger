import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_keep_awake.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/i18n/app_locale.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 设置页（蓝白扁平列表风格）。
class DebuggerSettingsPage extends StatefulWidget {
  /// 创建设置页。
  const DebuggerSettingsPage({super.key});

  @override
  State<DebuggerSettingsPage> createState() => _DebuggerSettingsPageState();
}

/// [DebuggerSettingsPage] 的状态：读写扫描 / 重连 / 换行等调试偏好。
class _DebuggerSettingsPageState extends State<DebuggerSettingsPage> {
  /// 单次扫描超时秒数。
  int _scanPeriod = 15;

  /// 断线后是否自动重连。
  bool _autoReconnect = false;

  /// 扫描结束后是否自动再扫（循环扫描）。
  bool _loopScan = false;

  /// 连接时默认请求的 MTU。
  int _defaultMtu = 517;

  /// 写入时默认追加的换行符。
  BleLineEnding _lineEnding = BleLineEnding.none;

  /// 活动连接 / 外围广播时保持亮屏。
  bool _keepScreenOn = false;

  /// 是否仍在从 KV 加载。
  bool _loading = true;

  /// 「更多设置」是否展开。
  bool _showMore = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 从缓存加载全部设置项。
  Future<void> _load() async {
    final cache = CacheData();
    final period = await cache.getInt(AppKeys.bleScanPeriodSecKey) ?? 15;
    final auto = await cache.getBool(AppKeys.bleAutoReconnectKey) ?? false;
    final loop = await cache.getBool(AppKeys.bleLoopScanKey) ?? false;
    final mtu = await cache.getInt(AppKeys.bleDefaultMtuKey) ?? 517;
    final ending = BlePayloadCodec.lineEndingFromKey(
      await cache.getString(AppKeys.bleLineEndingKey),
    );
    final keepScreen =
        await cache.getBool(AppKeys.bleKeepScreenOnKey) ?? false;
    if (!mounted) return;
    setState(() {
      _scanPeriod = period.clamp(5, 120);
      _autoReconnect = auto;
      _loopScan = loop;
      _defaultMtu = mtu.clamp(23, 517);
      _lineEnding = ending;
      _keepScreenOn = keepScreen;
      _loading = false;
    });
  }

  /// 弹出扫描周期选择并写入 KV。
  Future<void> _pickPeriod() async {
    final options = [5, 8, 12, 15, 20, 30, 60];
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in options)
              ListTile(
                title: Text('${s}s'),
                trailing: s == _scanPeriod
                    ? const Icon(Icons.check, color: DebuggerTheme.primary)
                    : null,
                onTap: () => Navigator.pop(ctx, s),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    setState(() => _scanPeriod = picked);
    await CacheData().setInt(AppKeys.bleScanPeriodSecKey, picked);
  }

  /// 弹出换行符选择并写入 KV。
  Future<void> _pickLineEnding() async {
    final picked = await showModalBottomSheet<BleLineEnding>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in BleLineEnding.values)
              ListTile(
                title: Text(_lineEndingLabel(e)),
                trailing: e == _lineEnding
                    ? const Icon(Icons.check, color: DebuggerTheme.primary)
                    : null,
                onTap: () => Navigator.pop(ctx, e),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    setState(() => _lineEnding = picked);
    await CacheData().setString(
      AppKeys.bleLineEndingKey,
      BlePayloadCodec.lineEndingToKey(picked),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(LocaleKeys.dbgSettingsTitle.tr),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                _valueTile(
                  LocaleKeys.language.tr,
                  Get.locale?.languageCode == 'zh'
                      ? LocaleKeys.langZh.tr
                      : LocaleKeys.langEn.tr,
                  onTap: _pickLocale,
                ),
                _valueTile(
                  LocaleKeys.dbgScanPeriod.tr,
                  '${_scanPeriod}s',
                  onTap: _pickPeriod,
                ),
                _switchTile(
                  LocaleKeys.dbgLoopScan.tr,
                  _loopScan,
                  (v) async {
                    setState(() => _loopScan = v);
                    await BleManager().setLoopScan(v);
                  },
                ),
                _switchTile(
                  LocaleKeys.dbgAutoReconnect.tr,
                  _autoReconnect,
                  (v) async {
                    setState(() => _autoReconnect = v);
                    await BleManager().setAutoReconnect(v);
                  },
                  subtitle: LocaleKeys.dbgAutoReconnectHint.tr,
                ),
                _switchTile(
                  LocaleKeys.dbgKeepScreenOn.tr,
                  _keepScreenOn,
                  (v) async {
                    setState(() => _keepScreenOn = v);
                    await BleKeepAwake().setPreference(v);
                  },
                  subtitle: LocaleKeys.dbgKeepScreenOnHint.tr,
                ),
                _valueTile(
                  LocaleKeys.dbgLineEnding.tr,
                  _lineEndingLabel(_lineEnding),
                  onTap: _pickLineEnding,
                  subtitle: LocaleKeys.dbgLineEndingHint.tr,
                ),
                _navTile(
                  LocaleKeys.dbgOpenLogs.tr,
                  () => Get.toNamed(AppRoutes.logViewer),
                ),
                _navTile(
                  LocaleKeys.dbgHistoryTitle.tr,
                  () => Get.toNamed(AppRoutes.bleDebuggerHistory),
                ),
                _navTile(
                  LocaleKeys.dbgPrivacyPermissions.tr,
                  openAppSettings,
                ),
                _navTile(
                  LocaleKeys.dbgAboutTitle.tr,
                  () => Get.toNamed(AppRoutes.about),
                ),
                _navTile(
                  LocaleKeys.dbgMoreSettings.tr,
                  () => setState(() => _showMore = !_showMore),
                ),
                if (_showMore) ...[
                  _valueTile(
                    LocaleKeys.dbgDefaultMtu.tr,
                    '$_defaultMtu',
                    onTap: _pickMtu,
                    subtitle: LocaleKeys.dbgDefaultMtuHint.tr,
                  ),
                  _navTile(
                    LocaleKeys.homeOpenMap.tr,
                    () => Get.toNamed(AppRoutes.locationMap),
                  ),
                ],
              ],
            ),
    );
  }

  /// 弹出默认 MTU 选择并写入 KV。
  Future<void> _pickMtu() async {
    final options = [23, 185, 247, 517];
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in options)
              ListTile(
                title: Text('$m'),
                trailing: m == _defaultMtu
                    ? const Icon(Icons.check, color: DebuggerTheme.primary)
                    : null,
                onTap: () => Navigator.pop(ctx, m),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    setState(() => _defaultMtu = picked);
    await CacheData().setInt(AppKeys.bleDefaultMtuKey, picked);
  }

  /// 弹出语言选择并应用 [AppLocale]。
  Future<void> _pickLocale() async {
    final picked = await showModalBottomSheet<Locale>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(LocaleKeys.langZh.tr),
              onTap: () => Navigator.pop(ctx, AppLocale.zhCN),
            ),
            ListTile(
              title: Text(LocaleKeys.langEn.tr),
              onTap: () => Navigator.pop(ctx, AppLocale.enUS),
            ),
          ],
        ),
      ),
    );
    if (picked != null) await AppLocale.apply(picked);
    if (mounted) setState(() {});
  }

  /// 标题 + 右侧当前值的列表行。
  Widget _valueTile(
    String title,
    String value, {
    VoidCallback? onTap,
    String? subtitle,
  }) {
    return Column(
      children: [
        ListTile(
          title: Text(
            title,
            style: const TextStyle(fontSize: 16, color: DebuggerTheme.textPrimary),
          ),
          subtitle: subtitle == null
              ? null
              : Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    color: DebuggerTheme.textSecondary,
                  ),
                ),
          trailing: Text(
            value,
            style: const TextStyle(
              fontSize: 15,
              color: DebuggerTheme.textSecondary,
            ),
          ),
          onTap: onTap,
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        ),
        const Divider(height: 1, indent: 20, endIndent: 20),
      ],
    );
  }

  /// 带 Switch 的设置行。
  Widget _switchTile(
    String title,
    bool value,
    ValueChanged<bool> onChanged, {
    String? subtitle,
  }) {
    return Column(
      children: [
        SwitchListTile(
          title: Text(
            title,
            style: const TextStyle(fontSize: 16, color: DebuggerTheme.textPrimary),
          ),
          subtitle: subtitle == null
              ? null
              : Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    color: DebuggerTheme.textSecondary,
                  ),
                ),
          value: value,
          onChanged: onChanged,
          activeThumbColor: Colors.white,
          activeTrackColor: DebuggerTheme.primary,
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        ),
        const Divider(height: 1, indent: 20, endIndent: 20),
      ],
    );
  }

  /// 可导航的列表行（右侧 chevron）。
  Widget _navTile(String title, VoidCallback onTap) {
    return Column(
      children: [
        ListTile(
          title: Text(
            title,
            style: const TextStyle(fontSize: 16, color: DebuggerTheme.textPrimary),
          ),
          trailing: const Icon(
            Icons.chevron_right,
            color: DebuggerTheme.iconMuted,
          ),
          onTap: onTap,
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        ),
        const Divider(height: 1, indent: 20, endIndent: 20),
      ],
    );
  }

  /// 换行符枚举的展示文案。
  String _lineEndingLabel(BleLineEnding e) {
    return switch (e) {
      BleLineEnding.none => LocaleKeys.dbgLineEndingNone.tr,
      BleLineEnding.lf => 'LF',
      BleLineEnding.crlf => 'CRLF',
      BleLineEnding.cr => 'CR',
    };
  }
}
