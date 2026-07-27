/// 应用级常量与 SharedPreferences / 持久化测试用的键名。
class AppKeys {
  /// 应用显示名称。
  static const String appName = 'BLE调试助手';

  /// 默认语言环境描述，例如 `zh-CN`。
  static const String defaultLocale = 'zh-CN';

  /// 语言环境在 KV 中的键。
  static const String localeKey = 'locale';

  /// 最近连接的 BLE 设备 ID。
  static const String lastBleDeviceIdKey = 'connected_ble_device';

  /// 用户协议是否同意。
  static const String agreeKey = 'agree';

  /// 是否已完成首次语言选择。
  static const String languageChosenKey = 'language_chosen';

  /// KV 持久化自测：计数器键（点击 +1 → 杀进程 → 再启动验证）。
  static const String persistKvCounterKey = 'persist_test.kv_counter';

  /// KV 持久化自测：上次写入时间字符串。
  static const String persistKvUpdatedAtKey = 'persist_test.kv_updated_at';

  /// DB 持久化自测：在 `kv_backup` 表中的键名。
  static const String persistDbCounterKey = 'persist_test.db_counter';

  // —— BLE 调试器 ——

  /// 已隐藏设备 ID 列表（`StringList`）。
  static const String bleHiddenDevicesKey = 'ble_hidden_devices';

  /// 扫描周期（秒）。
  static const String bleScanPeriodSecKey = 'ble_scan_period_sec';

  /// 自动重连开关。
  static const String bleAutoReconnectKey = 'ble_auto_reconnect';

  /// 循环搜索开关。
  static const String bleLoopScanKey = 'ble_loop_scan';

  /// 活动连接 / 外围广播时保持亮屏。
  static const String bleKeepScreenOnKey = 'ble_keep_screen_on';

  /// 默认 MTU。
  static const String bleDefaultMtuKey = 'ble_default_mtu';

  /// 换行符：`none` / `lf` / `crlf` / `cr`。
  static const String bleLineEndingKey = 'ble_line_ending';

  /// 外围模式配置 JSON。
  static const String blePeripheralProfileKey = 'ble_peripheral_profile';

  /// 自定义外围设备库 JSON（多设备列表）。
  static const String blePeripheralCustomLibraryKey =
      'ble_peripheral_custom_library';

  /// 历史连接设备列表 JSON。
  static const String bleHistoryKey = 'ble_device_history';

  /// 按设备记忆 **用户偏好** MTU 的键前缀，完整键为 `ble_mtu_<deviceId>`。
  static const String bleMtuPrefix = 'ble_mtu_';

  /// 按设备记忆 **显示** 格式：`ble_display_format_<deviceId>`。
  static const String bleDisplayFormatPrefix = 'ble_display_format_';

  /// 按设备记忆 **发送** 格式：`ble_send_format_<deviceId>`。
  static const String bleSendFormatPrefix = 'ble_send_format_';

  /// 旧版混合格式键（仅迁移读取用）。
  static const String bleFormatPrefix = 'ble_format_';

  /// 按设备记忆写入模式：`ble_write_mode_<deviceId>`。
  static const String bleWriteModePrefix = 'ble_write_mode_';

  /// 按设备记忆已开启 Notify 的特征 UUID 列表：`ble_notify_<deviceId>`。
  static const String bleNotifyPrefix = 'ble_notify_';

  /// 按设备记忆上次选中的写入特征 UUID：`ble_write_char_<deviceId>`。
  static const String bleWriteCharPrefix = 'ble_write_char_';

  /// 按设备记忆发送历史 JSON：`ble_send_history_<deviceId>`（最多 100 条）。
  static const String bleSendHistoryPrefix = 'ble_send_history_';
}
