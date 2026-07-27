import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/log/app_log.dart';

/// 本地日志 / 崩溃文件列表与内容查看。
class LogViewerPage extends StatefulWidget {
  /// 创建日志查看页。
  const LogViewerPage({super.key});

  @override
  State<LogViewerPage> createState() => _LogViewerPageState();
}

class _LogViewerPageState extends State<LogViewerPage> {
  List<File> _files = [];
  File? _selected;
  String _content = '';
  bool _loading = true;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final files = await AppLog.listFiles();
    setState(() {
      _files = files;
      _loading = false;
      if (_selected != null &&
          !_files.any((f) => f.path == _selected!.path)) {
        _selected = null;
        _content = '';
      }
    });
  }

  Future<void> _open(File file) async {
    setState(() {
      _selected = file;
      _content = '…';
    });
    final text = await AppLog.readFile(file);
    if (!mounted) return;
    setState(() => _content = text);
  }

  Future<void> _clear() async {
    final ok = await Get.dialog<bool>(
      AlertDialog(
        title: Text(LocaleKeys.logClearConfirmTitle.tr),
        content: Text(LocaleKeys.logClearConfirmBody.tr),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: Text(LocaleKeys.cancel.tr),
          ),
          FilledButton(
            onPressed: () => Get.back(result: true),
            child: Text(LocaleKeys.confirm.tr),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await AppLog.clearAll();
    setState(() {
      _selected = null;
      _content = '';
    });
    await _reload();
  }

  Future<void> _writeSampleCrash() async {
    await AppLog.crash(
      'ManualTest',
      'sample crash for local viewer',
      StackTrace.current,
    );
    await AppLog.i('LogViewer', 'wrote sample crash');
    await _reload();
    Get.snackbar(LocaleKeys.logTitle.tr, LocaleKeys.logSampleCrashDone.tr);
  }

  Future<void> _exportSelected() async {
    final file = _selected;
    if (file == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      await AppLog.flush();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/plain')],
          subject: p.basename(file.path),
          text: LocaleKeys.logExportSubject.tr,
        ),
      );
    } catch (e) {
      Get.snackbar(
        LocaleKeys.logTitle.tr,
        LocaleKeys.logExportFailed.trParams({'error': '$e'}),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportAllZip() async {
    if (_exporting) return;
    if (_files.isEmpty) {
      Get.snackbar(LocaleKeys.logTitle.tr, LocaleKeys.logEmpty.tr);
      return;
    }
    setState(() => _exporting = true);
    try {
      final zip = await AppLog.exportZip();
      if (zip == null) {
        Get.snackbar(LocaleKeys.logTitle.tr, LocaleKeys.logEmpty.tr);
        return;
      }
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(zip.path, mimeType: 'application/zip')],
          subject: p.basename(zip.path),
          text: LocaleKeys.logExportSubject.tr,
        ),
      );
    } catch (e) {
      Get.snackbar(
        LocaleKeys.logTitle.tr,
        LocaleKeys.logExportFailed.trParams({'error': '$e'}),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dir = AppLog.directory?.path ?? '—';
    return Scaffold(
      appBar: AppBar(
        title: Text(LocaleKeys.logTitle.tr),
        actions: [
          if (_exporting)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else ...[
            IconButton(
              tooltip: LocaleKeys.logExportSelected.tr,
              onPressed: _selected == null ? null : _exportSelected,
              icon: const Icon(Icons.ios_share),
            ),
            IconButton(
              tooltip: LocaleKeys.logExportAll.tr,
              onPressed: _exportAllZip,
              icon: const Icon(Icons.folder_zip_outlined),
            ),
          ],
          IconButton(
            tooltip: LocaleKeys.refresh.tr,
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: LocaleKeys.logClear.tr,
            onPressed: _clear,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Text(
                    LocaleKeys.logDir.trParams({'path': dir}),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: _writeSampleCrash,
                        child: Text(LocaleKeys.logWriteSampleCrash.tr),
                      ),
                      TextButton(
                        onPressed: _exportAllZip,
                        child: Text(LocaleKeys.logExportAll.tr),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 160,
                  child: _files.isEmpty
                      ? Center(child: Text(LocaleKeys.logEmpty.tr))
                      : ListView.builder(
                          itemCount: _files.length,
                          itemBuilder: (context, index) {
                            final f = _files[index];
                            final name = p.basename(f.path);
                            final selected = _selected?.path == f.path;
                            return ListTile(
                              dense: true,
                              selected: selected,
                              leading: Icon(
                                name.startsWith('crash_')
                                    ? Icons.bug_report
                                    : Icons.description_outlined,
                              ),
                              title: Text(name),
                              trailing: IconButton(
                                tooltip: LocaleKeys.logExportSelected.tr,
                                icon: const Icon(Icons.share_outlined),
                                onPressed: () async {
                                  await _open(f);
                                  await _exportSelected();
                                },
                              ),
                              onTap: () => _open(f),
                            );
                          },
                        ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: _selected == null
                      ? Center(child: Text(LocaleKeys.logPickHint.tr))
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(12),
                          child: SelectableText(
                            _content,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                            ),
                          ),
                        ),
                ),
              ],
            ),
    );
  }
}
