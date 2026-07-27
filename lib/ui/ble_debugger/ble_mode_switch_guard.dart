import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';

/// 中心 / 外围互斥切换确认。
abstract final class BleModeSwitchGuard {
  /// 中心是否占用适配器（扫描或已连接）。
  static bool get isCentralBusy =>
      BleManager().isScanningNow || BleManager().hasConnections;

  /// 外围是否正在广播。
  static bool get isPeripheralBusy => BlePeripheralManager().isAdvertising;

  /// 进入外围或启动广播前：若中心占用则弹窗；确认后暂停中心并禁止循环扫描重启。
  static Future<bool> ensureCentralYielded(BuildContext context) async {
    if (isCentralBusy) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(LocaleKeys.dbgModeSwitchTitle.tr),
          content: Text(LocaleKeys.dbgModeSwitchToPeripheralBody.tr),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(LocaleKeys.cancel.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(LocaleKeys.dbgModeSwitchConfirm.tr),
            ),
          ],
        ),
      );
      if (ok != true) return false;
    }
    await BleManager().pauseCentral(disconnect: true);
    return true;
  }

  /// 离开外围 Tab 前：若正在广播则弹窗，确认后停止广播并恢复中心能力。
  static Future<bool> ensurePeripheralStopped(BuildContext context) async {
    if (isPeripheralBusy) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(LocaleKeys.dbgModeSwitchTitle.tr),
          content: Text(LocaleKeys.dbgModeSwitchLeavePeripheralBody.tr),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(LocaleKeys.cancel.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(LocaleKeys.dbgModeSwitchConfirm.tr),
            ),
          ],
        ),
      );
      if (ok != true) return false;
      try {
        await BlePeripheralManager().stop();
      } catch (_) {}
    }
    BleManager().resumeCentral();
    return true;
  }
}
