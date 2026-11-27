import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 本地文件日志与崩溃落盘；可在 [LogViewerPage] 中查看。
///
/// 约束（避免乱存涨盘）：
/// - 仅写入应用私有目录 `…/logs/`，不上传、不写相册/外部存储
/// - 只有主动调用 [d]/[i]/[w]/[e]/[crash] 才落盘（不劫持全局 print）
/// - **release：仅 [w]/[e]/[crash] 落盘；[d]/[i] 只打控制台**
/// - 按日文件 `app_YYYYMMDD.log`；保留 [keepDays] 天
/// - 单日文件超过 [maxAppLogBytes] 则截断保留尾部
/// - 崩溃文件最多保留 [maxCrashFiles] 个（新覆盖旧）
class AppLog {
  AppLog._();

  /// 普通日志保留天数。
  static const keepDays = 7;

  /// 单日 `app_*.log` 最大字节数（约 2MB）。
  static const maxAppLogBytes = 2 * 1024 * 1024;

  /// 崩溃文件最多保留个数。
  static const maxCrashFiles = 20;

  static Directory? _dir;
  static IOSink? _sink;
  static String? _currentDay;

  /// 日志目录（`…/logs`）。
  static Directory? get directory => _dir;

  /// 初始化日志目录与当日文件；应在业务启动最早调用。
  static Future<void> init() async {
    if (kIsWeb) return;
    final root = await getApplicationSupportDirectory();
    _dir = Directory(p.join(root.path, 'logs'));
    if (!await _dir!.exists()) {
      await _dir!.create(recursive: true);
    }
    await _prune();
    await _rollIfNeeded();
    await i('AppLog', 'init dir=${_dir!.path} keepDays=$keepDays');
  }

  static Future<void> _prune() async {
    if (_dir == null || !await _dir!.exists()) return;
    final now = DateTime.now();
    final cutoff = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: keepDays));
    final crashes = <File>[];

    for (final entity in _dir!.listSync()) {
      if (entity is! File || !entity.path.endsWith('.log')) continue;
      final name = p.basename(entity.path);

      if (name.startsWith('app_') && name.length >= 12) {
        final stamp = name.substring(4, 12); // YYYYMMDD
        final day = _parseDay(stamp);
        if (day != null && day.isBefore(cutoff)) {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }
        await _trimIfOversized(entity);
      } else if (name.startsWith('crash_')) {
        crashes.add(entity);
      }
    }

    crashes.sort((a, b) => b.path.compareTo(a.path));
    for (var i = maxCrashFiles; i < crashes.length; i++) {
      try {
        await crashes[i].delete();
      } catch (_) {}
    }
  }

  static DateTime? _parseDay(String yyyymmdd) {
    if (yyyymmdd.length != 8) return null;
    final y = int.tryParse(yyyymmdd.substring(0, 4));
    final m = int.tryParse(yyyymmdd.substring(4, 6));
    final d = int.tryParse(yyyymmdd.substring(6, 8));
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static Future<void> _trimIfOversized(File file) async {
    try {
      if (!await file.exists()) return;
      final len = await file.length();
      if (len <= maxAppLogBytes) return;

      if (_sink != null &&
          _currentDay != null &&
          file.path.endsWith('app_$_currentDay.log')) {
        await _sink?.flush();
        await _sink?.close();
        _sink = null;
      }

      final raf = await file.open();
      await raf.setPosition(len - maxAppLogBytes);
      final bytes = await raf.read(maxAppLogBytes);
      await raf.close();
      await file.writeAsBytes(bytes, flush: true);
    } catch (e) {
      debugPrint('AppLog trim failed: $e');
    }
  }

  static Future<void> _rollIfNeeded() async {
    final day = _dayStamp(DateTime.now());
    if (_sink != null && _currentDay == day) return;
    await _sink?.flush();
    await _sink?.close();
    _currentDay = day;
    final file = File(p.join(_dir!.path, 'app_$day.log'));
    await _trimIfOversized(file);
    _sink = file.openWrite(mode: FileMode.append);
  }

  static String _dayStamp(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}'
      '${t.month.toString().padLeft(2, '0')}'
      '${t.day.toString().padLeft(2, '0')}';

  static String _ts(DateTime t) =>
      '${_dayStamp(t)}-'
      '${t.hour.toString().padLeft(2, '0')}'
      '${t.minute.toString().padLeft(2, '0')}'
      '${t.second.toString().padLeft(2, '0')}.'
      '${t.millisecond.toString().padLeft(3, '0')}';

  /// 串行写队列：并发打日志时避免 `_sink.write` 与 `flush` 交叉，
  /// 触发 “Bad state: StreamSink is bound to a stream”。
  static Future<void> _writeQueue = Future<void>.value();

  static Future<void> _write(String level, String tag, String message) {
    final next = _writeQueue.then((_) => _writeNow(level, tag, message));
    // 单条失败不阻塞后续写入。
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  static Future<void> _writeNow(
    String level,
    String tag,
    String message,
  ) async {
    if (kIsWeb || _dir == null) {
      debugPrint('[$level] $tag: $message');
      return;
    }
    final now = DateTime.now();
    final line = '${_ts(now)} [$level] $tag: $message\n';
    debugPrint(line.trimRight());
    try {
      await _rollIfNeeded();
      _sink?.write(line);
      // 不每行 flush，降低 IO；关键节点仍 flush
      if (level == 'E' || level == 'CRASH' || level == 'W') {
        await _sink?.flush();
      }
    } catch (e) {
      debugPrint('AppLog write failed: $e');
    }
  }

  /// Debug（仅 debug 构建落盘，release 只打控制台）。
  static Future<void> d(String tag, String message) async {
    if (kReleaseMode) {
      debugPrint('[D] $tag: $message');
      return;
    }
    await _write('D', tag, message);
  }

  /// Info：debug 落盘；release 只打控制台，避免 I 刷满本地日志。
  static Future<void> i(String tag, String message) async {
    if (kReleaseMode) {
      debugPrint('[I] $tag: $message');
      return;
    }
    await _write('I', tag, message);
  }

  /// Warning（始终落盘）。
  static Future<void> w(String tag, String message) =>
      _write('W', tag, message);

  /// Error（始终落盘；可选堆栈）。
  static Future<void> e(
    String tag,
    Object error, [
    StackTrace? stack,
  ]) async {
    final msg = stack == null ? '$error' : '$error\n$stack';
    await _write('E', tag, msg);
  }

  static String? _lastCrashKey;
  static DateTime? _lastCrashAt;

  /// 网络抖动等可恢复错误：只记 [e]，不单独建 crash 文件。
  static bool _isTransient(Object error) {
    final s = error.toString();
    return s.contains('HandshakeException') ||
        s.contains('SocketException') ||
        s.contains('ClientException') ||
        s.contains('HttpException') ||
        s.contains('NetworkImageLoadException') ||
        s.contains('Connection closed') ||
        s.contains('Connection terminated') ||
        s.contains('Failed host lookup');
  }

  /// 短时相同异常去重（多通道 FlutterError/Zone/PlatformDispatcher 会重复上报）。
  static bool _shouldWriteCrashFile(String key) {
    final now = DateTime.now();
    if (_lastCrashKey == key &&
        _lastCrashAt != null &&
        now.difference(_lastCrashAt!) < const Duration(seconds: 5)) {
      return false;
    }
    _lastCrashKey = key;
    _lastCrashAt = now;
    return true;
  }

  /// 未捕获异常统一入口：瞬时网络错误降级为 [e]；其余写一条 crash（去重）。
  static Future<void> reportUncaught(
    String source,
    Object error,
    StackTrace? stack,
  ) async {
    if (_isTransient(error)) {
      await e(source, error, stack);
      return;
    }
    await crash(source, error, stack);
  }

  /// 崩溃/未捕获异常：写入独立 `crash_*.log`（5 秒内同文案只写 1 份），并记入当日 app 日志。
  static Future<void> crash(
    String source,
    Object error,
    StackTrace? stack,
  ) async {
    final key = error.toString();
    final writeFile = _shouldWriteCrashFile(key);
    await _write(
      'CRASH',
      source,
      writeFile ? key : '$key (deduped, skip file)',
    );
    if (!writeFile || kIsWeb || _dir == null) return;
    try {
      final body =
          'source=$source\nerror=$error\nstack=\n${stack ?? StackTrace.current}\n';
      final name = 'crash_${_ts(DateTime.now())}.log';
      final file = File(p.join(_dir!.path, name));
      await file.writeAsString(body);
      await _prune();
    } catch (e) {
      debugPrint('AppLog crash file failed: $e');
    }
  }

  /// 列出日志/崩溃文件（新→旧）。
  static Future<List<File>> listFiles() async {
    if (_dir == null || !await _dir!.exists()) return [];
    final files = _dir!
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.log'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// 读取文本；过大时截断尾部保留。
  static Future<String> readFile(File file, {int maxChars = 200000}) async {
    if (!await file.exists()) return '';
    final text = await file.readAsString();
    if (text.length <= maxChars) return text;
    return '…(truncated)\n${text.substring(text.length - maxChars)}';
  }

  /// 导出前刷新当日日志缓冲。
  static Future<void> flush() async {
    try {
      await _sink?.flush();
    } catch (_) {}
  }

  /// 将全部日志打成 zip（位于临时目录），供系统分享/另存。
  ///
  /// 无日志时返回 `null`。
  static Future<File?> exportZip() async {
    if (kIsWeb || _dir == null) return null;
    await flush();
    final files = await listFiles();
    if (files.isEmpty) return null;

    final tmp = await getTemporaryDirectory();
    final stamp = _ts(DateTime.now()).replaceAll('.', '-');
    final out = File(p.join(tmp.path, 'sifli_logs_$stamp.zip'));
    if (await out.exists()) {
      await out.delete();
    }

    final encoder = ZipFileEncoder();
    encoder.create(out.path);
    for (final f in files) {
      encoder.addFile(f);
    }
    await encoder.close();
    return out;
  }

  /// 清空全部日志文件。
  static Future<void> clearAll() async {
    await _sink?.flush();
    await _sink?.close();
    _sink = null;
    _currentDay = null;
    if (_dir == null) return;
    if (await _dir!.exists()) {
      for (final entity in _dir!.listSync()) {
        if (entity is File && entity.path.endsWith('.log')) {
          await entity.delete();
        }
      }
    }
    await _rollIfNeeded();
    await i('AppLog', 'cleared');
  }
}
