import 'package:flutter/material.dart';

/// BLE 调试器视觉常量（对齐蓝白设备列表风格）。
abstract class DebuggerTheme {
  /// 主题蓝（主色）。
  static const Color primary = Color(0xFF1E88E5);

  /// 主题蓝加深（按下 / 强调）。
  static const Color primaryDark = Color(0xFF1565C0);

  /// 页面背景灰。
  static const Color scaffoldBg = Color(0xFFF2F3F5);

  /// 卡片 / AppBar 底栏白底。
  static const Color cardBg = Colors.white;

  /// 主文字色。
  static const Color textPrimary = Color(0xFF212121);

  /// 次要文字色。
  static const Color textSecondary = Color(0xFF9E9E9E);

  /// 分割线色。
  static const Color divider = Color(0xFFE0E0E0);

  /// 弱化图标色。
  static const Color iconMuted = Color(0xFFBDBDBD);

  /// 苹方（PingFang）优先；Android 等无该字体时走回退栈。
  static const String fontFamily = 'PingFang SC';

  /// 字体回退栈（含苹方、系统无衬线）。
  static const List<String> fontFamilyFallback = [
    'PingFang SC',
    'PingFang TC',
    'SF Pro Text',
    'Helvetica Neue',
    'Noto Sans CJK SC',
    'Source Han Sans SC',
    'Roboto',
    'sans-serif',
  ];

  /// 将 [base] 套用调试器字体与主文字色。
  static TextTheme _textTheme(TextTheme base) {
    return base.apply(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      bodyColor: textPrimary,
      displayColor: textPrimary,
    );
  }

  /// 构建调试器 [ThemeData]（Material 3 + 蓝白风格）。
  static ThemeData appTheme() {
    final base = ColorScheme.fromSeed(
      seedColor: primary,
      primary: primary,
      brightness: Brightness.light,
    );
    final textTheme = _textTheme(ThemeData(useMaterial3: true).textTheme);
    return ThemeData(
      colorScheme: base,
      useMaterial3: true,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      textTheme: textTheme,
      primaryTextTheme: _textTheme(ThemeData(useMaterial3: true).primaryTextTheme),
      scaffoldBackgroundColor: scaffoldBg,
      appBarTheme: AppBarTheme(
        backgroundColor: primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      // AppBar.bottom 里的 TabBar 默认会继承白色指示器，这里强制主题蓝。
      tabBarTheme: const TabBarThemeData(
        labelColor: primary,
        unselectedLabelColor: textSecondary,
        indicatorColor: primary,
        indicator: UnderlineTabIndicator(
          borderSide: BorderSide(color: primary, width: 3),
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: divider,
        overlayColor: WidgetStatePropertyAll(Color(0x141E88E5)),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: primary,
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: Colors.white,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
        ),
      ),
      dividerColor: divider,
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return Colors.white;
          return Colors.white;
        }),
        trackColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return primary;
          return const Color(0xFFBDBDBD);
        }),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: Colors.white,
        selectedItemColor: primary,
        unselectedItemColor: const Color(0xFF9E9E9E),
        type: BottomNavigationBarType.fixed,
        elevation: 8,
        selectedLabelStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
        unselectedLabelStyle: TextStyle(
          fontSize: 12,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
      ),
    );
  }
}
