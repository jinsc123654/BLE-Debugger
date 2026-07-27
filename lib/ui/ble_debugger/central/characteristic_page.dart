import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/payload_codec_bar.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 特征读写 / Notify 页。
class CharacteristicPage extends StatefulWidget {
  /// 创建特征页。
  const CharacteristicPage({super.key});

  @override
  State<CharacteristicPage> createState() => _CharacteristicPageState();
}

/// [CharacteristicPage] 的状态：读写、Notify 与 IO 日志。
class _CharacteristicPageState extends State<CharacteristicPage> {
  /// 路由传入的目标特征。
  BluetoothCharacteristic? _char;

  /// 当前编解码格式。
  BlePayloadFormat _format = BlePayloadFormat.hex;

  /// 发送时追加的换行符（来自设置 KV）。
  BleLineEnding _lineEnding = BleLineEnding.none;

  /// 写入输入框。
  final _input = TextEditingController();

  /// IO 日志行（新在前，最多约 200 条）。
  final _log = <String>[];

  /// Notify 值订阅。
  StreamSubscription<List<int>>? _notifySub;

  /// 是否已开启 Notify/Indicate。
  bool _notifying = false;

  /// 读写操作进行中，用于禁用按钮。
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final arg = Get.arguments;
    if (arg is BluetoothCharacteristic) {
      _char = arg;
    }
    _loadEnding();
  }

  /// 从设置读取默认换行符。
  Future<void> _loadEnding() async {
    final key = await CacheData().getString(AppKeys.bleLineEndingKey);
    if (!mounted) return;
    setState(() {
      _lineEnding = BlePayloadCodec.lineEndingFromKey(key);
    });
  }

  @override
  void dispose() {
    _notifySub?.cancel();
    if (_notifying && _char != null) {
      BleManager().setNotify(_char!, false);
    }
    _input.dispose();
    super.dispose();
  }

  /// 将一帧字节按当前格式解码并插入日志顶部。
  void _appendLog(String prefix, List<int> bytes) {
    final text = BlePayloadCodec.decode(bytes, _format);
    final ts = TimeOfDay.now().format(context);
    setState(() {
      _log.insert(0, '[$ts] $prefix $text');
      if (_log.length > 200) _log.removeLast();
    });
  }

  /// 读取特征并记入日志。
  Future<void> _read() async {
    final c = _char;
    if (c == null) return;
    setState(() => _busy = true);
    try {
      final bytes = await BleManager().readCharacteristic(c);
      _appendLog('←', bytes);
    } catch (e) {
      Get.snackbar(LocaleKeys.bleSnackbarTitle.tr, '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 编码输入框内容并写入；[withoutResponse] 为无响应写。
  Future<void> _write({required bool withoutResponse}) async {
    final c = _char;
    if (c == null) return;
    final encoded = BlePayloadCodec.encode(_input.text, _format);
    if (encoded == null) {
      Get.snackbar(
        LocaleKeys.bleSnackbarTitle.tr,
        LocaleKeys.dbgEncodeFailed.tr,
      );
      return;
    }
    final payload = BlePayloadCodec.appendLineEnding(encoded, _lineEnding);
    setState(() => _busy = true);
    try {
      await BleManager().writeCharacteristic(
        c,
        payload,
        withoutResponse: withoutResponse,
      );
      _appendLog('→', payload);
    } catch (e) {
      Get.snackbar(LocaleKeys.bleSnackbarTitle.tr, '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 开关 Notify/Indicate，并订阅/取消 onValueReceived。
  Future<void> _toggleNotify() async {
    final c = _char;
    if (c == null) return;
    setState(() => _busy = true);
    try {
      final next = !_notifying;
      await BleManager().setNotify(c, next);
      await _notifySub?.cancel();
      _notifySub = null;
      if (next) {
        _notifySub = c.onValueReceived.listen((bytes) {
          if (!mounted) return;
          _appendLog('N', bytes);
        });
      }
      setState(() => _notifying = next);
    } catch (e) {
      Get.snackbar(LocaleKeys.bleSnackbarTitle.tr, '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _char;
    if (c == null) {
      return Scaffold(
        appBar: AppBar(title: Text(LocaleKeys.dbgCharTitle.tr)),
        body: const Center(child: Text('No characteristic')),
      );
    }
    final p = c.properties;

    return Scaffold(
      appBar: AppBar(title: Text(LocaleKeys.dbgCharTitle.tr)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText(c.uuid.str),
                const SizedBox(height: 8),
                PayloadCodecBar(
                  value: _format,
                  onChanged: (f) => setState(() => _format = f),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _input,
                  decoration: InputDecoration(
                    labelText: LocaleKeys.dbgPayloadInput.tr,
                    border: const OutlineInputBorder(),
                  ),
                  minLines: 1,
                  maxLines: 3,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (p.read)
                      FilledButton(
                        onPressed: _busy ? null : _read,
                        child: Text(LocaleKeys.dbgRead.tr),
                      ),
                    if (p.write)
                      FilledButton.tonal(
                        onPressed: _busy
                            ? null
                            : () => _write(withoutResponse: false),
                        child: Text(LocaleKeys.dbgWrite.tr),
                      ),
                    if (p.writeWithoutResponse)
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _write(withoutResponse: true),
                        child: Text(LocaleKeys.dbgWriteNoRsp.tr),
                      ),
                    if (p.notify || p.indicate)
                      OutlinedButton(
                        onPressed: _busy ? null : _toggleNotify,
                        child: Text(
                          _notifying
                              ? LocaleKeys.dbgNotifyOff.tr
                              : LocaleKeys.dbgNotifyOn.tr,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Text(LocaleKeys.dbgIoLog.tr,
                    style: Theme.of(context).textTheme.titleSmall),
                const Spacer(),
                TextButton(
                  onPressed: () => setState(() => _log.clear()),
                  child: Text(LocaleKeys.logClear.tr),
                ),
              ],
            ),
          ),
          Expanded(
            child: _log.isEmpty
                ? Center(child: Text(LocaleKeys.dbgIoLogEmpty.tr))
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _log.length,
                    itemBuilder: (_, i) => SelectableText(_log[i]),
                  ),
          ),
        ],
      ),
    );
  }
}
