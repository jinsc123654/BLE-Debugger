import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/utils/cache_data.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// 活动连接亮屏：设置开启后，中心有连接或外围正在广播时禁止息屏。
class BleKeepAwake {
  /// 返回单例。
  factory BleKeepAwake() => _instance;

  static final BleKeepAwake _instance = BleKeepAwake._();

  BleKeepAwake._();

  bool _preferenceOn = false;
  bool _listening = false;
  bool _wakelockOn = false;

  /// 设置页开关状态。
  bool get preferenceOn => _preferenceOn;

  /// 从 KV 加载并挂接连接 / 广播监听。
  Future<void> init() async {
    _preferenceOn =
        await CacheData().getBool(AppKeys.bleKeepScreenOnKey) ?? false;
    if (!_listening) {
      _listening = true;
      BleManager().connectionsListenable.addListener(_onStateChanged);
      BlePeripheralManager().addListener(_onStateChanged);
    }
    await sync();
  }

  /// 更新开关并立即同步亮屏状态。
  Future<void> setPreference(bool enabled) async {
    _preferenceOn = enabled;
    await CacheData().setBool(AppKeys.bleKeepScreenOnKey, enabled);
    await sync();
  }

  void _onStateChanged() {
    // ignore: discarded_futures
    sync();
  }

  /// 按当前连接 / 广播状态启用或关闭系统亮屏锁。
  Future<void> sync() async {
    final needKeep = _preferenceOn &&
        (BleManager().connectedDevices.isNotEmpty ||
            BlePeripheralManager().isAdvertising);
    if (needKeep == _wakelockOn) return;
    try {
      if (needKeep) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
      _wakelockOn = needKeep;
    } catch (_) {
      // 部分桌面 / 无 Activity 场景可能失败，忽略
    }
  }
}
