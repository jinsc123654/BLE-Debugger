import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/capsule_toast.dart';
import 'package:sifli_companion/utils/external_browser.dart';

/// 关于页：应用信息与开发者介绍。
class AboutPage extends StatefulWidget {
  /// 创建关于页。
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  static const _developerSpaceUrl = 'https://space.bilibili.com/34165842';

  String _version = '';
  String _buildNumber = '';

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _version = info.version;
        _buildNumber = info.buildNumber;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _version = '1.0.2';
        _buildNumber = '';
      });
    }
  }

  Future<void> _openDeveloperSpace() async {
    final ok = await ExternalBrowser.open(_developerSpaceUrl);
    if (ok || !mounted) return;
    await Clipboard.setData(const ClipboardData(text: _developerSpaceUrl));
    if (!mounted) return;
    CapsuleToast.show(context, LocaleKeys.dbgAboutLinkCopied.tr);
  }

  @override
  Widget build(BuildContext context) {
    final verText = _version.isEmpty
        ? '…'
        : (_buildNumber.isEmpty
            ? _version
            : '$_version ($_buildNumber)');

    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(LocaleKeys.dbgAboutTitle.tr),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ClipOval(
                child: Image.asset(
                  'assets/icons/developer_logo.png',
                  width: 112,
                  height: 112,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                AppKeys.appName,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  color: DebuggerTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                LocaleKeys.dbgAboutVersion.trParams({'v': verText}),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  color: DebuggerTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              InkWell(
                onTap: _openDeveloperSpace,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    LocaleKeys.dbgAboutDeveloperName.tr,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: DebuggerTheme.primary,
                      decoration: TextDecoration.underline,
                      decorationColor: DebuggerTheme.primary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),
          _infoCard(
            title: LocaleKeys.dbgAboutApp.tr,
            body: LocaleKeys.dbgAboutAppDesc.tr,
          ),
          const SizedBox(height: 12),
          _infoCard(
            body: LocaleKeys.dbgAboutThanks.tr,
          ),
          const SizedBox(height: 28),
          Text(
            LocaleKeys.dbgAboutCopyright.tr,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              color: DebuggerTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoCard({
    String? title,
    required String body,
  }) {
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (title != null) ...[
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: DebuggerTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Text(
                body,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: DebuggerTheme.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
