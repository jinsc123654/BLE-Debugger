import 'dart:io';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// 打开外部链接（优先系统浏览器）。
class ExternalBrowser {
  ExternalBrowser._();

  static const MethodChannel _channel = MethodChannel('ble_debugger/files');

  /// 用系统浏览器打开 [url]；成功返回 `true`。
  static Future<bool> open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return false;
    }

    if (Platform.isAndroid) {
      try {
        final ok = await _channel.invokeMethod<bool>('openUrl', {'url': url});
        if (ok == true) return true;
      } catch (_) {}
    }

    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
