/// 静态资源路径常量。
abstract class AppAssets {
  /// 应用图标（应用内展示，256px）。
  static const appIcon = 'assets/icons/ble_debugger.png';

  /// 应用图标源图（1024px，启动器生成用）。
  static const appIconLauncher = 'assets/icons/ble_debugger_1024.png';

  /// @Deprecated 旧码表图标，保留路径以免外部引用报错。
  static const bikeComputer = appIcon;

  /// @Deprecated 旧码表矢量。
  static const bikeComputerSvg = 'assets/icons/bike_computer.svg';

  /// @Deprecated 旧启动器源图。
  static const bikeComputerLauncher = appIconLauncher;
}
