import 'package:get/get.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ui/ble_debugger/ble_debugger_shell.dart';
import 'package:sifli_companion/ui/ble_debugger/central/connected_device_page.dart';
import 'package:sifli_companion/ui/ble_debugger/central/device_detail_page.dart';
import 'package:sifli_companion/ui/ble_debugger/central/device_history_page.dart';
import 'package:sifli_companion/ui/ble_debugger/central/send_history_page.dart';
import 'package:sifli_companion/ui/ble_debugger/central/hidden_devices_page.dart';
import 'package:sifli_companion/ui/ble_debugger/files/companion_fs_page.dart';
import 'package:sifli_companion/ui/ble_debugger/peripheral/peripheral_custom_list_page.dart';
import 'package:sifli_companion/ui/ble_debugger/peripheral/peripheral_custom_page.dart';
import 'package:sifli_companion/ui/ble_debugger/settings/about_page.dart';
import 'package:sifli_companion/ui/log/log_viewer_page.dart';
import 'package:sifli_companion/ui/map/location_map_page.dart';
import 'package:sifli_companion/ui/misc/not_found_page.dart';
import 'package:sifli_companion/ui/welcome/language_setup_page.dart';
import 'package:sifli_companion/ui/welcome/welcome_page.dart';

/// GetX 路由表：页面工厂与 Binding 注册。
///
/// 新增页面：先在 [AppRoutes] 加常量，再在 [routes] 加 [GetPage]。
class AppPages {
  /// 全部 [GetPage] 列表，交给 [GetMaterialApp.getPages]。
  static final routes = <GetPage<dynamic>>[
    GetPage(
      name: AppRoutes.languageSetup,
      page: () => const LanguageSetupPage(),
    ),
    GetPage(
      name: AppRoutes.welcome,
      page: () => const WelcomePage(),
    ),
    GetPage(
      name: AppRoutes.home,
      page: () => const BleDebuggerShell(),
    ),
    GetPage(
      name: AppRoutes.bleDebugger,
      page: () => const BleDebuggerShell(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerDetail,
      page: () => const DeviceDetailPage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerServices,
      page: () => const ConnectedDevicePage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerHidden,
      page: () => const HiddenDevicesPage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerHistory,
      page: () => const DeviceHistoryPage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerSendHistory,
      page: () => const SendHistoryPage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerChar,
      page: () => const ConnectedDevicePage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerFiles,
      page: () => const CompanionFsPage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerPeripheralCustom,
      page: () => const PeripheralCustomListPage(),
    ),
    GetPage(
      name: AppRoutes.bleDebuggerPeripheralCustomEdit,
      page: () => const PeripheralCustomPage(),
    ),
    GetPage(
      name: AppRoutes.logViewer,
      page: () => const LogViewerPage(),
    ),
    GetPage(
      name: AppRoutes.locationMap,
      page: () => const LocationMapPage(),
    ),
    GetPage(
      name: AppRoutes.about,
      page: () => const AboutPage(),
    ),
  ];

  /// 未知路由回退页。
  static final unknown = GetPage<dynamic>(
    name: AppRoutes.notFound,
    page: () => const NotFoundPage(),
  );
}
