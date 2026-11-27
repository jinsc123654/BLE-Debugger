import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/ble_mode_switch_guard.dart';
import 'package:sifli_companion/ui/ble_debugger/central/central_scan_page.dart';
import 'package:sifli_companion/ui/ble_debugger/files/companion_fs_page.dart';
import 'package:sifli_companion/ui/ble_debugger/peripheral/peripheral_page.dart';
import 'package:sifli_companion/ui/ble_debugger/settings/debugger_settings_page.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// BLE 调试器四 Tab 壳：设备 / 文件 / 外围模式 / 设置。
class BleDebuggerShell extends StatefulWidget {
  /// 创建调试器壳。
  const BleDebuggerShell({super.key});

  @override
  State<BleDebuggerShell> createState() => _BleDebuggerShellState();
}

/// [BleDebuggerShell] 的状态：维护当前 Tab，中心/外围切换时确认互斥。
class _BleDebuggerShellState extends State<BleDebuggerShell> {
  /// 「设备」Tab 索引。
  static const int _devicesTab = 0;

  /// 「文件」Tab 索引。
  static const int _filesTab = 1;

  /// 「外围模式」Tab 索引。
  static const int _peripheralTab = 2;

  /// 当前底部导航索引。
  int _index = _devicesTab;

  /// 文件页句柄：切到该 Tab 时才懒加载文件服务（避免启动即发现/配对）。
  final GlobalKey<CompanionFsPageState> _filesKey =
      GlobalKey<CompanionFsPageState>();

  /// 四个 Tab 对应的页面（[IndexedStack] 保活，切换不销毁）。
  late final List<Widget> _pages = <Widget>[
    const CentralScanPage(),
    CompanionFsPage(key: _filesKey, asTab: true),
    const PeripheralPage(),
    const DebuggerSettingsPage(),
  ];

  /// 切换 Tab；中心↔外围互斥时弹窗确认。
  Future<void> _onTabSelected(int i) async {
    if (i == _index) return;
    final previous = _index;

    // 离开外围：若正在广播，确认后停止
    if (_index == _peripheralTab && i != _peripheralTab) {
      final ok = await BleModeSwitchGuard.ensurePeripheralStopped(context);
      if (!ok || !mounted) return;
    }

    // 进入外围：若中心扫描/连接占用，确认后让出适配器
    if (i == _peripheralTab && _index != _peripheralTab) {
      final ok = await BleModeSwitchGuard.ensureCentralYielded(context);
      if (!ok || !mounted) return;
    }

    // 进入设备页：若仍在广播（异常残留），再确认停一次
    if (i == _devicesTab && BlePeripheralManager().isAdvertising) {
      final ok = await BleModeSwitchGuard.ensurePeripheralStopped(context);
      if (!ok || !mounted) return;
    }

    if (!mounted) return;
    setState(() => _index = i);
    if (previous == _filesTab) {
      _filesKey.currentState?.onTabHidden();
    }
    if (i == _filesTab) {
      _filesKey.currentState?.onTabShown();
    }
  }

  @override
  void dispose() {
    if (BlePeripheralManager().isAdvertising) {
      BlePeripheralManager().stop();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        onTap: _onTabSelected,
        selectedItemColor: DebuggerTheme.primary,
        unselectedItemColor: DebuggerTheme.textSecondary,
        backgroundColor: Colors.white,
        type: BottomNavigationBarType.fixed,
        items: [
          BottomNavigationBarItem(
            icon: const Icon(Icons.bluetooth),
            label: LocaleKeys.dbgTabDevices.tr,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.folder_outlined),
            label: LocaleKeys.dbgFsTab.tr,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.sensors),
            label: LocaleKeys.dbgTabPeripheral.tr,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.settings),
            label: LocaleKeys.dbgTabSettings.tr,
          ),
        ],
      ),
    );
  }
}
