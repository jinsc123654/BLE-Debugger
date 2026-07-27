import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:sifli_companion/log/app_log.dart';

/// 设置系统蓝牙适配器名称（绕开 peripheral 插件 setName 同名死等）。
abstract final class BleAdapterName {
  static const _channel = MethodChannel('ble_debugger/files');

  /// 当前适配器名称；失败返回空串。
  static Future<String> current() async {
    try {
      return await FlutterBluePlus.adapterName;
    } catch (_) {
      return '';
    }
  }

  /// 将适配器名设为 [name]；已相同则立即返回。失败仅记日志。
  static Future<bool> ensure(String name) async {
    if (!Platform.isAndroid) return false;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    try {
      final now = await current();
      if (now == trimmed) return true;
      await _channel.invokeMethod<String>(
        'setBluetoothAdapterName',
        <String, dynamic>{'name': trimmed},
      );
      return true;
    } catch (e) {
      await AppLog.w('Peripheral', 'ensureAdapterName failed: $e');
      return false;
    }
  }

  /// 若当前名已是 [desired]，先改成临时名，避免插件 setName 同名不回调。
  static Future<void> nudgeIfSame(String desired) async {
    if (!Platform.isAndroid) return;
    final now = await current();
    if (now != desired) return;
    final tmp = desired.length >= 10 ? 'SiFliTmp' : '${desired}_';
    await ensure(tmp);
  }
}
