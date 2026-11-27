import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/app/app_pages.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_keep_awake.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/lea_test_bridge.dart';
import 'package:sifli_companion/db/db_manager.dart';
import 'package:sifli_companion/i18n/app_locale.dart';
import 'package:sifli_companion/i18n/app_translations.dart';
import 'package:sifli_companion/log/app_log.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 应用入口。
///
/// 启动顺序：日志 → 蓝牙软初始化 → [CacheData] → [DBManager] → [runApp]。
void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    await AppLog.init();

    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      unawaited(
        AppLog.reportUncaught(
          'FlutterError',
          details.exception,
          details.stack,
        ),
      );
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(AppLog.reportUncaught('PlatformDispatcher', error, stack));
      return true;
    };

    FlutterBluePlus.setLogLevel(LogLevel.none);
    await BleManager().init();
    await LeaTestBridge.instance.init();
    await CacheData().initInfo();
    await DBManager().initDB();
    await BleKeepAwake().init();
    await AppLog.i('main', 'services ready, agreed=${CacheData().hasAgreed}');

    runApp(const MyApp());
  }, (error, stack) {
    unawaited(AppLog.reportUncaught('Zone', error, stack));
  });
}

/// 根组件：注册路由表与多语言。
class MyApp extends StatelessWidget {
  /// 创建根组件。
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final cache = CacheData();
    final String initial;
    if (!cache.hasLanguageChosen) {
      initial = AppRoutes.languageSetup;
    } else if (!cache.hasAgreed) {
      initial = AppRoutes.welcome;
    } else {
      initial = AppRoutes.home;
    }

    return GetMaterialApp(
      title: AppKeys.appName,
      theme: DebuggerTheme.appTheme(),
      translations: AppTranslations(),
      locale: AppLocale.currentFromCache(),
      fallbackLocale: AppLocale.fallback,
      supportedLocales: AppLocale.supported,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      initialRoute: initial,
      getPages: AppPages.routes,
      unknownRoute: AppPages.unknown,
      defaultTransition: Transition.cupertino,
    );
  }
}
