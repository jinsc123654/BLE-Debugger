import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/i18n/app_locale.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/log/app_log.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 首次启动：隐私协议前选择语言。
class LanguageSetupPage extends StatefulWidget {
  /// 创建语言选择页。
  const LanguageSetupPage({super.key});

  @override
  State<LanguageSetupPage> createState() => _LanguageSetupPageState();
}

class _LanguageSetupPageState extends State<LanguageSetupPage> {
  Locale _selected = AppLocale.zhCN;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _selected = AppLocale.currentFromCache();
  }

  Future<void> _continue() async {
    if (_busy) return;
    setState(() => _busy = true);
    await AppLocale.apply(_selected);
    await CacheData().setLanguageChosen(true);
    await AppLog.i('LanguageSetup', 'chosen=${AppLocale.toTag(_selected)}');
    if (CacheData().hasAgreed) {
      Get.offAllNamed(AppRoutes.home);
    } else {
      Get.offAllNamed(AppRoutes.welcome);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 48),
              Text(
                LocaleKeys.languageSetupTitle.tr,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                  color: DebuggerTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                LocaleKeys.languageSetupSubtitle.tr,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  color: DebuggerTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 40),
              _langCard(
                locale: AppLocale.zhCN,
                title: LocaleKeys.langZh.tr,
                subtitle: '简体中文',
              ),
              const SizedBox(height: 12),
              _langCard(
                locale: AppLocale.enUS,
                title: LocaleKeys.langEn.tr,
                subtitle: 'English',
              ),
              const Spacer(),
              FilledButton(
                onPressed: _busy ? null : _continue,
                style: FilledButton.styleFrom(
                  backgroundColor: DebuggerTheme.primary,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Text(LocaleKeys.languageSetupContinue.tr),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _langCard({
    required Locale locale,
    required String title,
    required String subtitle,
  }) {
    final selected = _selected.languageCode == locale.languageCode;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: selected ? DebuggerTheme.primary : DebuggerTheme.divider,
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () async {
          setState(() => _selected = locale);
          await AppLocale.apply(locale);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 13,
                        color: DebuggerTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: selected
                    ? DebuggerTheme.primary
                    : DebuggerTheme.iconMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
