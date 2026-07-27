import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/ble_device_session.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/capsule_toast.dart';

/// 当前连接设备的发送历史：可再次发送；循环发送仅一条记录。
class SendHistoryPage extends StatefulWidget {
  /// 创建发送历史页。
  const SendHistoryPage({super.key});

  @override
  State<SendHistoryPage> createState() => _SendHistoryPageState();
}

/// [SendHistoryPage] 的状态：监听会话并支持重发 / 回填输入框。
class _SendHistoryPageState extends State<SendHistoryPage> {
  /// 路由传入的设备 remoteId。
  String? _deviceId;

  /// 对应设备会话（可未连接，用于加载磁盘历史）。
  BleDeviceSession? _session;

  @override
  void initState() {
    super.initState();
    final arg = Get.arguments;
    if (arg is String) {
      _deviceId = arg;
      // 即使尚未连接会话，也创建会话以加载磁盘历史。
      _session = BleManager().sessionOf(arg);
      _session?.addListener(_onSession);
      unawaited(_session!.ensureSendHistoryLoaded());
    }
  }

  /// 会话变更时刷新列表。
  void _onSession() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    CapsuleToast.dismiss();
    _session?.removeListener(_onSession);
    super.dispose();
  }

  /// 将时间格式化为 `HH:mm:ss.SSS`。
  String _formatTime(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(at.hour)}:${two(at.minute)}:${two(at.second)}.'
        '${at.millisecond.toString().padLeft(3, '0')}';
  }

  /// 按历史条目再次发送。
  Future<void> _resend(BleSendHistoryEntry e) async {
    final id = _deviceId;
    if (id == null) return;
    final ok = await BleManager().resendHistory(id, e);
    if (!mounted) return;
    CapsuleToast.show(
      context,
      ok ? LocaleKeys.dbgResendOk.tr : LocaleKeys.dbgResendFail.tr,
      error: !ok,
    );
  }

  /// 将历史内容回填到会话输入框并返回上一页。
  Future<void> _applyToInput(BleSendHistoryEntry e) async {
    final session = _session;
    if (session == null) return;
    session.inputText = e.text;
    session.sendFormat = e.sendFormat;
    session.writeMode = e.writeMode;
    session.touch();
    Get.back();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final list = session?.sendHistory ?? const <BleSendHistoryEntry>[];

    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(LocaleKeys.dbgSendHistory.tr),
        actions: [
          if (list.isNotEmpty)
            IconButton(
              tooltip: LocaleKeys.dbgClearSendHistory.tr,
              onPressed: () {
                session?.clearSendHistory();
              },
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: session == null
          ? Center(child: Text(LocaleKeys.dbgSendHistoryEmpty.tr))
          : list.isEmpty
              ? Center(child: Text(LocaleKeys.dbgSendHistoryEmpty.tr))
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final e = list[i];
                    return Material(
                      color: DebuggerTheme.cardBg,
                      child: ListTile(
                        title: Text(
                          e.text,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${_formatTime(e.at)}  ·  '
                            '${BlePayloadCodec.formatLabel(e.sendFormat)}'
                            '${e.fromLoop ? '  ·  ${LocaleKeys.dbgLoopSend.tr}' : ''}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: DebuggerTheme.textSecondary,
                            ),
                          ),
                        ),
                        isThreeLine: true,
                        trailing: Wrap(
                          spacing: 4,
                          children: [
                            IconButton(
                              tooltip: LocaleKeys.dbgApplySend.tr,
                              onPressed: () => _applyToInput(e),
                              icon: const Icon(Icons.edit_note),
                              color: DebuggerTheme.primary,
                            ),
                            IconButton(
                              tooltip: LocaleKeys.dbgResend.tr,
                              onPressed: () => _resend(e),
                              icon: const Icon(Icons.send),
                              color: DebuggerTheme.primary,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
