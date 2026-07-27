import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/ble_device_history.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// 历史设备：展示连过的设备及其固化配置，支持单删 / 清空。
class DeviceHistoryPage extends StatefulWidget {
  /// 创建历史设备页。
  const DeviceHistoryPage({super.key});

  @override
  State<DeviceHistoryPage> createState() => _DeviceHistoryPageState();
}

/// [DeviceHistoryPage] 的状态：加载历史条目并处理删除确认。
class _DeviceHistoryPageState extends State<DeviceHistoryPage> {
  /// 历史设备条目（含偏好快照）。
  List<BleHistoryEntry> _items = [];

  /// 是否仍在加载。
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  /// 重新加载历史列表与偏好摘要。
  Future<void> _reload() async {
    final list = await BleDeviceHistory().loadWithPrefs();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  /// 确认后删除单条历史。
  Future<void> _removeOne(BleHistoryEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(LocaleKeys.dbgHistoryDelete.tr),
        content: Text(
          LocaleKeys.dbgHistoryDeleteBody.trParams({'name': e.name}),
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
    await BleDeviceHistory().remove(e.id);
    await _reload();
  }

  /// 确认后清空全部历史。
  Future<void> _clearAll() async {
    if (_items.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(LocaleKeys.dbgHistoryClearAll.tr),
        content: Text(LocaleKeys.dbgHistoryClearAllBody.tr),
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
    await BleDeviceHistory().clearAll();
    await _reload();
  }

  /// 将毫秒时间戳格式化为可读字符串。
  String _formatTime(int ms) {
    if (ms <= 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return dt.toString().substring(0, 19);
  }

  /// 汇总条目固化配置为单行摘要。
  String _prefsSummary(BleHistoryEntry e) {
    final parts = <String>[];
    if (e.mtu != null) parts.add('MTU ${e.mtu}');
    if (e.format != null) parts.add('显示 ${e.format!.toUpperCase()}');
    if (e.sendFormat != null) parts.add('发送 ${e.sendFormat!.toUpperCase()}');
    if (e.writeMode != null) parts.add(e.writeMode!);
    if (e.notifyUuids.isNotEmpty) {
      parts.add('Notify×${e.notifyUuids.length}');
    }
    if (e.writeCharUuid != null && e.writeCharUuid!.isNotEmpty) {
      parts.add('Write ${e.writeCharUuid}');
    }
    if (parts.isEmpty) return LocaleKeys.dbgHistoryNoPrefs.tr;
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(LocaleKeys.dbgHistoryTitle.tr),
        actions: [
          if (_items.isNotEmpty)
            TextButton(
              onPressed: _clearAll,
              child: Text(
                LocaleKeys.dbgHistoryClearAll.tr,
                style: const TextStyle(color: Colors.white),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? Center(
                  child: Text(
                    LocaleKeys.dbgHistoryEmpty.tr,
                    style: const TextStyle(color: DebuggerTheme.textSecondary),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: _items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 1),
                  itemBuilder: (context, i) {
                    final e = _items[i];
                    return Material(
                      color: Colors.white,
                      child: ListTile(
                        contentPadding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                        title: Text(
                          e.name,
                          style: const TextStyle(
                            fontSize: 16,
                          ),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.id,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: DebuggerTheme.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${LocaleKeys.dbgHistoryLastConnected.tr}: ${_formatTime(e.lastConnectedAtMs)}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: DebuggerTheme.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _prefsSummary(e),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: DebuggerTheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: LocaleKeys.dbgHistoryDelete.tr,
                          onPressed: () => _removeOne(e),
                          icon: const Icon(
                            Icons.delete_outline,
                            color: DebuggerTheme.textSecondary,
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
