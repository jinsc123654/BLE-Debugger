/// GetX 命名路由常量。
///
/// 与 [AppPages.routes] 中的 `name` 一一对应。
abstract class AppRoutes {
  /// 首次启动语言选择。
  static const languageSetup = '/language';

  /// 首次启动欢迎页。
  static const welcome = '/welcome';

  /// 主页：BLE 调试器三 Tab。
  static const home = '/';

  /// BLE 调试器三 Tab 壳（与 [home] 同页，兼容旧跳转）。
  static const bleDebugger = '/ble/debugger';

  /// 调试器：设备详情（广播 + RSSI）。
  static const bleDebuggerDetail = '/ble/debugger/detail';

  /// 调试器：已连接服务列表。
  static const bleDebuggerServices = '/ble/debugger/services';

  /// 调试器：已隐藏设备。
  static const bleDebuggerHidden = '/ble/debugger/hidden';

  /// 调试器：历史设备。
  static const bleDebuggerHistory = '/ble/debugger/history';

  /// 调试器：当前连接的发送历史。
  static const bleDebuggerSendHistory = '/ble/debugger/send-history';

  /// 调试器：特征读写。
  static const bleDebuggerChar = '/ble/debugger/char';

  /// 调试器：设备文件（BLE MTP / Companion FS）。
  static const bleDebuggerFiles = '/ble/debugger/files';

  /// 调试器：外围自定义设备列表。
  static const bleDebuggerPeripheralCustom = '/ble/debugger/peripheral/custom';

  /// 调试器：外围自定义设备编辑（参数：设备 id 字符串）。
  static const bleDebuggerPeripheralCustomEdit =
      '/ble/debugger/peripheral/custom/edit';

  /// 本地日志 / 崩溃查看。
  static const logViewer = '/log';

  /// 定位与地图。
  static const locationMap = '/map';

  /// 关于。
  static const about = '/about';

  /// 未知路由回退页。
  static const notFound = '/404';
}
