import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/ble/peripheral/custom_peripheral_library.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_presets.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/capsule_toast.dart';

/// 自定义外围设备列表：创建 / 分享 / 导入，点进编辑页。
class PeripheralCustomListPage extends StatefulWidget {
  /// 创建自定义设备列表页。
  const PeripheralCustomListPage({super.key});

  @override
  State<PeripheralCustomListPage> createState() =>
      _PeripheralCustomListPageState();
}

class _PeripheralCustomListPageState extends State<PeripheralCustomListPage> {
  final _lib = CustomPeripheralLibrary.instance;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    CapsuleToast.dismiss();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await _lib.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  Future<void> _refresh() async {
    await _lib.load();
    if (mounted) setState(() {});
  }

  Future<void> _openEdit(String id) async {
    CapsuleToast.dismiss();
    final mgr = BlePeripheralManager();
    final device = _lib.findById(id);
    if (device == null) return;

    // 广播中不可切换到另一套 GATT
    if (mgr.isAdvertising) {
      final active = mgr.profile;
      final same = PeripheralPreset.parseId(active.presetId) ==
              PeripheralPresetId.custom &&
          _lib.activeId == id;
      if (!same) {
        CapsuleToast.show(
          context,
          LocaleKeys.dbgSimCustomBusyAdv.tr,
          error: true,
        );
        return;
      }
    } else {
      await _lib.setActive(id);
      await mgr.updateProfile(device.profile);
    }

    await Get.toNamed(
      AppRoutes.bleDebuggerPeripheralCustomEdit,
      arguments: id,
    );
    if (!mounted) return;
    await _refresh();
  }

  Future<void> _create() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final mgr = BlePeripheralManager();
      if (mgr.isAdvertising) {
        CapsuleToast.show(
          context,
          LocaleKeys.dbgSimCustomBusyAdv.tr,
          error: true,
        );
        return;
      }
      final device = await _lib.create();
      await mgr.updateProfile(device.profile);
      if (!mounted) return;
      await Get.toNamed(
        AppRoutes.bleDebuggerPeripheralCustomEdit,
        arguments: device.id,
      );
      if (!mounted) return;
      await _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share(CustomPeripheralDevice device) async {
    final body = _lib.exportDeviceJson(device);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy_all_outlined),
              title: Text(LocaleKeys.dbgSimCustomShareCopy.tr),
              onTap: () => Navigator.pop(ctx, 'copy'),
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: Text(LocaleKeys.dbgSimCustomShareSystem.tr),
              onTap: () => Navigator.pop(ctx, 'system'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;

    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: body));
      if (!mounted) return;
      CapsuleToast.show(context, LocaleKeys.dbgCopied.tr);
      return;
    }

    final safeName = device.name
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    final fileName =
        'ble_custom_${safeName.isEmpty ? 'device' : safeName}.json';
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(body, flush: true);
    if (!mounted) return;
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'application/json')],
        subject: LocaleKeys.dbgSimCustomShare.tr,
        text: body,
      ),
    );
  }

  Future<void> _delete(CustomPeripheralDevice device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(LocaleKeys.dbgSimCustomDelete.tr),
        content: Text(
          LocaleKeys.dbgSimCustomDeleteBody.trParams({'name': device.name}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(LocaleKeys.cancel.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(LocaleKeys.confirm.tr),
          ),
        ],
      ),
    );
    if (ok != true) return;

    final mgr = BlePeripheralManager();
    if (mgr.isAdvertising && _lib.activeId == device.id) {
      try {
        await mgr.stop();
      } catch (_) {}
    }
    await _lib.delete(device.id);
    final next = _lib.activeDevice;
    if (next != null &&
        !mgr.isAdvertising &&
        PeripheralPreset.parseId(mgr.profile.presetId) ==
            PeripheralPresetId.custom) {
      await mgr.updateProfile(next.profile);
    }
    if (mounted) setState(() {});
  }

  Future<void> _import() async {
    FocusScope.of(context).unfocus();
    final imported = await showDialog<CustomPeripheralDevice>(
      context: context,
      builder: (_) => _ImportDeviceDialog(library: _lib),
    );
    if (imported == null || !mounted) return;

    final mgr = BlePeripheralManager();
    if (!mgr.isAdvertising) {
      await mgr.updateProfile(imported.profile);
    }
    if (!mounted) return;
    CapsuleToast.dismiss();
    setState(() {});
    // 等对话框 / 输入法 Overlay 完全卸掉再跳转，避免 GlobalKey / disposed controller
    await Future<void>.delayed(const Duration(milliseconds: 320));
    if (!mounted) return;
    await _openEdit(imported.id);
  }

  @override
  Widget build(BuildContext context) {
    final list = _lib.devices;
    final advertising = BlePeripheralManager().isAdvertising;

    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(LocaleKeys.dbgSimCustomListTitle.tr),
        actions: [
          IconButton(
            tooltip: LocaleKeys.dbgSimCustomImport.tr,
            onPressed: _busy || advertising ? null : _import,
            icon: const Icon(Icons.file_download_outlined),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy || advertising ? null : _create,
        icon: const Icon(Icons.add),
        label: Text(LocaleKeys.dbgSimCustomCreate.tr),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      LocaleKeys.dbgSimCustomListEmpty.tr,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: DebuggerTheme.textSecondary,
                        height: 1.5,
                      ),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, i) {
                    final d = list[i];
                    final active = d.id == _lib.activeId;
                    return Material(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      elevation: 1,
                      shadowColor: Colors.black26,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _openEdit(d.id),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                          child: Row(
                            children: [
                              Icon(
                                Icons.bluetooth,
                                color: active
                                    ? DebuggerTheme.primary
                                    : DebuggerTheme.textSecondary,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            d.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              color: DebuggerTheme.textPrimary,
                                            ),
                                          ),
                                        ),
                                        if (active) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: DebuggerTheme.primary
                                                  .withValues(alpha: 0.12),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              LocaleKeys.dbgSimCustomActive.tr,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: DebuggerTheme.primary,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${LocaleKeys.dbgSimCustomBleName.tr}: '
                                      '${d.profile.deviceName} · '
                                      '${LocaleKeys.dbgSimCustomSvcCount.trParams({
                                        'n': '${d.profile.services.length}',
                                      })}',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: DebuggerTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: LocaleKeys.dbgSimCustomShare.tr,
                                onPressed: () => _share(d),
                                icon: const Icon(Icons.share_outlined),
                              ),
                              IconButton(
                                tooltip: LocaleKeys.dbgSimCustomDelete.tr,
                                onPressed: advertising && active
                                    ? null
                                    : () => _delete(d),
                                icon: const Icon(Icons.delete_outline),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

/// 导入对话框：自行持有 [TextEditingController]，避免关窗动画期间被外部 dispose。
class _ImportDeviceDialog extends StatefulWidget {
  const _ImportDeviceDialog({required this.library});

  final CustomPeripheralLibrary library;

  @override
  State<_ImportDeviceDialog> createState() => _ImportDeviceDialogState();
}

class _ImportDeviceDialogState extends State<_ImportDeviceDialog> {
  final _textCtrl = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _tryImport(String raw) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final device = await widget.library.importFromJsonText(raw);
      if (!mounted) return;
      FocusScope.of(context).unfocus();
      Navigator.pop(context, device);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = LocaleKeys.dbgSimCustomImportFail.tr;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(LocaleKeys.dbgSimCustomImportTitle.tr),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              LocaleKeys.dbgSimCustomImportHint.tr,
              style: const TextStyle(
                color: DebuggerTheme.textSecondary,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _textCtrl,
              maxLines: 8,
              enabled: !_busy,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
                labelText: 'JSON',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  final text = data?.text ?? '';
                  if (!mounted) return;
                  if (text.trim().isEmpty) {
                    setState(
                      () => _error = LocaleKeys.dbgSimCustomImportFail.tr,
                    );
                    return;
                  }
                  _textCtrl.text = text;
                  await _tryImport(text);
                },
          child: Text(LocaleKeys.dbgSimCustomImportPaste.tr),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(LocaleKeys.cancel.tr),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _tryImport(_textCtrl.text),
          child: Text(LocaleKeys.confirm.tr),
        ),
      ],
    );
  }
}
