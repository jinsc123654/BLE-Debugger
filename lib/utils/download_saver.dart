import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

/// 将文件导出到系统「下载」目录下的应用名称文件夹，便于文件管理器查找。
class DownloadSaver {
  /// 禁止实例化；仅提供静态方法。
  DownloadSaver._();

  /// Android 侧 `saveToDownloads` 的 MethodChannel。
  static const MethodChannel _channel = MethodChannel('ble_debugger/files');

  /// 与 Android `android:label` 一致，路径为 `Download/BLE调试助手/`。
  static const String appFolderName = 'BLE调试助手';

  /// 保存 UTF-8 文本；返回可读路径（Android 可能为内容 URI 或相对提示路径）。
  static Future<String> saveTextFile({
    required String fileName,
    required String content,
  }) {
    return saveBytesFile(
      fileName: fileName,
      bytes: Uint8List.fromList(utf8.encode(content)),
      mimeType: 'text/plain',
      asUtf8Text: content,
    );
  }

  /// 保存原始字节（真正的二进制，如 0x0D 0x0A 即为回车换行）。
  ///
  /// [asUtf8Text] 非空且 MIME 为 text 时，非 Android 路径优先按字符串写入。
  static Future<String> saveBytesFile({
    required String fileName,
    required Uint8List bytes,
    String mimeType = 'application/octet-stream',
    String? asUtf8Text,
  }) async {
    if (Platform.isAndroid) {
      final storage = await Permission.storage.status;
      if (storage.isDenied || storage.isRestricted) {
        await Permission.storage.request();
      }
      final args = <String, Object?>{
        'fileName': fileName,
        'bytes': bytes,
        'mimeType': mimeType,
        'subDir': appFolderName,
      };
      if (asUtf8Text != null) {
        args['content'] = asUtf8Text;
      }
      final path = await _channel.invokeMethod<String>('saveToDownloads', args);
      return path ?? 'Download/$appFolderName/$fileName';
    }

    final base =
        await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/$appFolderName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File('${dir.path}/$fileName');
    if (asUtf8Text != null && mimeType.startsWith('text/')) {
      await file.writeAsString(asUtf8Text, flush: true);
    } else {
      await file.writeAsBytes(bytes, flush: true);
    }
    return file.path;
  }
}
