import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/ble_device_session.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/ble/peripheral/custom_peripheral_library.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_presets.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/ble_mode_switch_guard.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/capsule_toast.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/draggable_send_fab.dart';

/// 自定义外围编辑页：GATT 配置 + 实时日志 / 发送 Notify（对齐中心模式）。
///
/// 路由参数为库内设备 [id]（字符串）。
class PeripheralCustomPage extends StatefulWidget {
  /// 创建自定义外围设置页。
  const PeripheralCustomPage({super.key});

  @override
  State<PeripheralCustomPage> createState() => _PeripheralCustomPageState();
}

class _PeripheralCustomPageState extends State<PeripheralCustomPage>
    with SingleTickerProviderStateMixin {
  final _configNameCtrl = TextEditingController();
  final _bleNameCtrl = TextEditingController();
  final _input = TextEditingController();
  final _delayCtrl = TextEditingController(text: '1000');
  final _filter = TextEditingController();
  final _logScroll = ScrollController();
  final _filterRevision = ValueNotifier<int>(0);
  final _lib = CustomPeripheralLibrary.instance;

  late final TabController _tabs;

  String? _deviceId;
  String _configName = '';
  PeripheralProfile _profile = PeripheralProfile();
  bool _loading = true;
  bool _advertising = false;
  bool _busy = false;
  bool _sendPanelOpen = false;
  String? _error;
  int _lastLogLen = 0;

  BlePeripheralManager get _mgr => BlePeripheralManager();

  PeripheralCharConfig? get _notifyChar {
    final uuid = _mgr.notifyCharUuid;
    if (uuid == null) return null;
    return _profile.findChar(uuid);
  }

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _tabs.addListener(() {
      if (_tabs.indexIsChanging) return;
      setState(() {});
      _maybeAutoScroll();
    });
    _mgr.addListener(_onMgr);
    final arg = Get.arguments;
    if (arg is String && arg.isNotEmpty) {
      _deviceId = arg;
    }
    _bootstrap();
  }

  void _onMgr() {
    if (!mounted) return;
    final mgr = _mgr;
    final logsLen = mgr.ioLogs.length;
    setState(() {
      _profile = mgr.profile;
      _advertising = mgr.isAdvertising;
    });
    if (logsLen != _lastLogLen) {
      _lastLogLen = logsLen;
      _maybeAutoScroll();
    }
  }

  Future<void> _bootstrap() async {
    final mgr = _mgr;
    await _lib.ensureLoaded();
    var id = _deviceId ?? _lib.activeId;
    var device = id != null ? _lib.findById(id) : null;

    if (device == null) {
      device = await _lib.create();
      id = device.id;
    }
    _deviceId = id;

    if (!mgr.isAdvertising) {
      await _lib.setActive(device.id);
      await mgr.updateProfile(device.profile);
    }

    final configName = device.name;
    if (!mounted) return;
    final profile = mgr.profile;
    PeripheralCharConfig? seed;
    if (mgr.notifyCharUuid != null) {
      seed = profile.findChar(mgr.notifyCharUuid!);
    }
    if (seed == null) {
      for (final s in profile.services) {
        for (final c in s.characteristics) {
          if (c.notifiable) {
            seed = c;
            break;
          }
        }
        if (seed != null) break;
      }
    }
    if (seed != null) {
      mgr.notifyCharUuid = seed.uuid;
      _syncSendFromChar(seed);
      _delayCtrl.text = '${seed.notifyIntervalMs}';
    } else {
      _input.text = mgr.inputText;
    }
    _sendPanelOpen = mgr.sendPanelExpanded;
    setState(() {
      _profile = profile;
      _configName = configName;
      _configNameCtrl.text = configName;
      _bleNameCtrl.text = profile.deviceName;
      _advertising = mgr.isAdvertising;
      _loading = false;
    });
  }

  void _syncSendFromChar(PeripheralCharConfig c) {
    final fmt = c.notifyFormat == 'ascii'
        ? BlePayloadFormat.ascii
        : BlePayloadFormat.hex;
    _mgr.sendFormat = fmt;
    final text = fmt == BlePayloadFormat.hex
        ? BlePayloadCodec.formatHexInput(c.notifyValue)
        : c.notifyValue;
    _mgr.inputText = text;
    _input.text = text;
  }

  @override
  void dispose() {
    CapsuleToast.dismiss();
    _mgr.sendPanelExpanded = _sendPanelOpen;
    _mgr.removeListener(_onMgr);
    _tabs.dispose();
    _configNameCtrl.dispose();
    _bleNameCtrl.dispose();
    _input.dispose();
    _delayCtrl.dispose();
    _filter.dispose();
    _filterRevision.dispose();
    _logScroll.dispose();
    super.dispose();
  }

  Future<void> _persist() async {
    final config = _configNameCtrl.text.trim().isEmpty
        ? '自定义设备'
        : _configNameCtrl.text.trim();
    _profile.deviceName = _bleNameCtrl.text.trim().isEmpty
        ? 'BLE-Custom'
        : _bleNameCtrl.text.trim();
    _profile.presetId = PeripheralPreset.idName(PeripheralPresetId.custom);
    await _mgr.updateProfile(_profile);

    final id = _deviceId;
    if (id == null) return;
    await _lib.upsert(
      CustomPeripheralDevice(
        id: id,
        name: config,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        profile: PeripheralProfile.fromJson(
          Map<String, dynamic>.from(_profile.toJson()),
        ),
      ),
    );
    if (mounted) {
      setState(() => _configName = config);
    }
  }

  Future<void> _toggleAdv() async {
    if (_busy) return;
    final mgr = _mgr;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      if (_advertising) {
        await mgr.stop();
      } else {
        final yielded = await BleModeSwitchGuard.ensureCentralYielded(context);
        if (!yielded || !mounted) {
          setState(() => _busy = false);
          return;
        }
        await _persist();
        await mgr.start();
      }
      if (!mounted) return;
      setState(() {
        _profile = mgr.profile;
        _advertising = mgr.isAdvertising;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _selectForNotify(PeripheralCharConfig c) {
    _mgr.notifyCharUuid = c.uuid;
    _syncSendFromChar(c);
    _delayCtrl.text = '${c.notifyIntervalMs}';
    setState(() => _sendPanelOpen = true);
  }

  Future<void> _applyInputToChar(PeripheralCharConfig c) async {
    final fmt = _mgr.sendFormat;
    final encoded = BlePayloadCodec.encode(_input.text, fmt);
    if (encoded == null) {
      CapsuleToast.show(
        context,
        LocaleKeys.dbgEncodeFailed.tr,
        error: true,
      );
      return;
    }
    c.notifyFormat = fmt == BlePayloadFormat.ascii ? 'ascii' : 'hex';
    if (c.notifyFormat == 'hex') {
      c.notifyValue =
          _input.text.replaceAll(RegExp(r'[\s,:]'), '').toUpperCase();
    } else {
      c.notifyValue = _input.text;
    }
    final hex = encoded
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    c.valueHex = hex;
    _mgr.inputText = _input.text;
    await _persist();
  }

  Future<void> _sendOnce() async {
    final c = _notifyChar;
    if (c == null || !c.notifiable) {
      CapsuleToast.show(
        context,
        LocaleKeys.dbgSimSelectNotifyHint.tr,
        error: true,
      );
      return;
    }
    if (!_advertising) {
      CapsuleToast.show(
        context,
        LocaleKeys.dbgStartAdvertising.tr,
        error: true,
      );
      return;
    }
    await _applyInputToChar(c);
    if (!mounted) return;
    if (BlePayloadCodec.encode(_input.text, _mgr.sendFormat) == null) return;
    await _mgr.pushSimNotifies([
      SimNotify(c.uuid, c.notifyBytes),
    ]);
    if (!mounted) return;
    CapsuleToast.show(context, LocaleKeys.dbgResendOk.tr);
  }

  Future<void> _setAutoNotify(bool enabled) async {
    final c = _notifyChar;
    if (c == null || !c.notifiable) {
      CapsuleToast.show(
        context,
        LocaleKeys.dbgSimSelectNotifyHint.tr,
        error: true,
      );
      return;
    }
    if (enabled) {
      final ms = int.tryParse(_delayCtrl.text.trim()) ?? 1000;
      if (ms < 50 || ms > 60000) {
        CapsuleToast.show(
          context,
          LocaleKeys.dbgSimNotifyIntervalInvalid.tr,
          error: true,
        );
        return;
      }
      await _applyInputToChar(c);
      if (!mounted) return;
      c.notifyAuto = true;
      c.notifyIntervalMs = ms.clamp(50, 60000);
    } else {
      c.notifyAuto = false;
    }
    await _persist();
    if (_advertising) {
      _mgr.restartSimulationTimer();
    }
    if (mounted) setState(() {});
  }

  Future<void> _setAutoInc(bool enabled) async {
    final c = _notifyChar;
    if (c == null) return;
    c.notifyAutoInc = enabled && c.notifyAuto;
    await _persist();
    if (mounted) setState(() {});
  }

  void _onSendInputChanged(String raw) {
    if (_mgr.sendFormat == BlePayloadFormat.hex) {
      final sel = _input.selection.baseOffset;
      final safeSel = sel.clamp(0, raw.length);
      final digitsBefore = raw
          .substring(0, safeSel)
          .replaceAll(RegExp(r'[^0-9a-fA-F]'), '')
          .length;
      final formatted = BlePayloadCodec.formatHexInput(raw);
      final offset =
          BlePayloadCodec.hexCaretForDigitCount(formatted, digitsBefore);
      if (formatted != raw || _input.selection.baseOffset != offset) {
        _input.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: offset),
        );
      }
      _mgr.inputText = formatted;
    } else {
      _mgr.inputText = raw;
    }
  }

  void _maybeAutoScroll() {
    if (!_mgr.autoScroll || _tabs.index != 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_logScroll.hasClients) return;
      _logScroll.jumpTo(0);
    });
  }

  List<BleLogEntry> get _filteredLogs {
    final q = _filter.text.trim().toLowerCase();
    return _mgr.ioLogs.where((e) {
      if (!_mgr.showSend && e.kind == BleLogKind.tx) return false;
      if (q.isEmpty) return true;
      return e.text.toLowerCase().contains(q) ||
          e.ts.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _editChar(PeripheralCharConfig c) async {
    final uuidCtrl = TextEditingController(text: c.uuid);
    final readCtrl = TextEditingController(text: c.readValue);
    final notifyCtrl = TextEditingController(text: c.notifyValue);
    var readable = c.readable;
    var writable = c.writable;
    var notifiable = c.notifiable;
    var readFormat = c.readFormat == 'ascii' ? 'ascii' : 'hex';
    var notifyFormat = c.notifyFormat == 'ascii' ? 'ascii' : 'hex';
    String? localError;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            Widget formatToggle({
              required String value,
              required ValueChanged<String> onChanged,
            }) {
              return SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'hex',
                    label: Text(LocaleKeys.dbgSimFmtHex.tr),
                  ),
                  ButtonSegment(
                    value: 'ascii',
                    label: Text(LocaleKeys.dbgSimFmtAscii.tr),
                  ),
                ],
                selected: {value},
                onSelectionChanged: (s) => onChanged(s.first),
              );
            }

            return AlertDialog(
              title: Text(LocaleKeys.dbgEditChar.tr),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: uuidCtrl,
                      decoration: const InputDecoration(labelText: 'UUID'),
                    ),
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(LocaleKeys.dbgRead.tr),
                      value: readable,
                      onChanged: (v) =>
                          setLocal(() => readable = v ?? true),
                    ),
                    if (readable) ...[
                      Text(
                        LocaleKeys.dbgSimReadPayload.tr,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      formatToggle(
                        value: readFormat,
                        onChanged: (v) => setLocal(() => readFormat = v),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: readCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: readFormat == 'hex'
                              ? LocaleKeys.dbgSimValueHex.tr
                              : LocaleKeys.dbgSimValueAscii.tr,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(LocaleKeys.dbgWrite.tr),
                      value: writable,
                      onChanged: (v) =>
                          setLocal(() => writable = v ?? true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(LocaleKeys.dbgNotifyOn.tr),
                      value: notifiable,
                      onChanged: (v) =>
                          setLocal(() => notifiable = v ?? true),
                    ),
                    if (notifiable) ...[
                      Text(
                        LocaleKeys.dbgSimNotifyPayload.tr,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      formatToggle(
                        value: notifyFormat,
                        onChanged: (v) => setLocal(() => notifyFormat = v),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: notifyCtrl,
                        maxLines: 2,
                        decoration: InputDecoration(
                          labelText: notifyFormat == 'hex'
                              ? LocaleKeys.dbgSimValueHex.tr
                              : LocaleKeys.dbgSimValueAscii.tr,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ],
                    if (localError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        localError!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(LocaleKeys.cancel.tr),
                ),
                FilledButton(
                  onPressed: () {
                    final fmtRead = readFormat == 'ascii'
                        ? BlePayloadFormat.ascii
                        : BlePayloadFormat.hex;
                    final fmtNotify = notifyFormat == 'ascii'
                        ? BlePayloadFormat.ascii
                        : BlePayloadFormat.hex;
                    if (readable &&
                        BlePayloadCodec.encode(readCtrl.text, fmtRead) ==
                            null) {
                      setLocal(
                        () => localError = LocaleKeys.dbgEncodeFailed.tr,
                      );
                      return;
                    }
                    if (notifiable &&
                        BlePayloadCodec.encode(notifyCtrl.text, fmtNotify) ==
                            null) {
                      setLocal(
                        () => localError = LocaleKeys.dbgEncodeFailed.tr,
                      );
                      return;
                    }
                    Navigator.pop(ctx, true);
                  },
                  child: Text(LocaleKeys.confirm.tr),
                ),
              ],
            );
          },
        );
      },
    );

    if (ok == true) {
      c.uuid = uuidCtrl.text.trim();
      c.readable = readable;
      c.writable = writable;
      c.notifiable = notifiable;
      c.readFormat = readFormat;
      c.notifyFormat = notifyFormat;
      if (readFormat == 'hex') {
        c.readValue =
            readCtrl.text.replaceAll(RegExp(r'[\s,:]'), '').toUpperCase();
      } else {
        c.readValue = readCtrl.text;
      }
      if (notifyFormat == 'hex') {
        c.notifyValue =
            notifyCtrl.text.replaceAll(RegExp(r'[\s,:]'), '').toUpperCase();
      } else {
        c.notifyValue = notifyCtrl.text;
      }
      if (!notifiable) {
        c.notifyAuto = false;
        c.notifyAutoInc = false;
      }
      final encoded = BlePayloadCodec.encode(
        c.readValue,
        c.readFormat == 'ascii'
            ? BlePayloadFormat.ascii
            : BlePayloadFormat.hex,
      );
      if (encoded != null) {
        c.valueHex = encoded
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join()
            .toUpperCase();
      }
      await _persist();
      if (_advertising) {
        _mgr.restartSimulationTimer();
      }
      if (_mgr.notifyCharUuid != null &&
          _profile.findChar(_mgr.notifyCharUuid!) == c) {
        _syncSendFromChar(c);
      }
      setState(() {});
    }
    uuidCtrl.dispose();
    readCtrl.dispose();
    notifyCtrl.dispose();
  }

  Future<void> _addService() async {
    final uuidCtrl = TextEditingController(
      text: '0000FFF0-0000-1000-8000-00805F9B34FB',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(LocaleKeys.dbgAddService.tr),
        content: TextField(
          controller: uuidCtrl,
          decoration: const InputDecoration(labelText: 'Service UUID'),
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
    if (ok == true) {
      _profile.services.add(
        PeripheralServiceConfig(
          uuid: uuidCtrl.text.trim(),
          characteristics: [
            PeripheralCharConfig(
              uuid: '0000FFF1-0000-1000-8000-00805F9B34FB',
              readValue: 'Hello',
              readFormat: 'ascii',
              notifyValue: 'Notify',
              notifyFormat: 'ascii',
            ),
          ],
        ),
      );
      await _persist();
      setState(() {});
    }
    uuidCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(
          _configName.isEmpty
              ? LocaleKeys.dbgSimCustomTitle.tr
              : _configName,
        ),
        actions: [
          if (_advertising)
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      try {
                        await _mgr.stop();
                      } catch (e) {
                        if (mounted) setState(() => _error = '$e');
                      } finally {
                        if (mounted) setState(() => _busy = false);
                      }
                    },
              icon: const Icon(Icons.stop_circle_outlined),
              label: Text(LocaleKeys.dbgStopAdvertising.tr),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: ColoredBox(
            color: DebuggerTheme.cardBg,
            child: TabBar(
              controller: _tabs,
              labelColor: DebuggerTheme.primary,
              unselectedLabelColor: DebuggerTheme.textSecondary,
              indicatorColor: DebuggerTheme.primary,
              indicator: const UnderlineTabIndicator(
                borderSide: BorderSide(
                  color: DebuggerTheme.primary,
                  width: 3,
                ),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: DebuggerTheme.divider,
              tabs: [
                Tab(text: LocaleKeys.dbgTabBleServices.tr),
                Tab(text: LocaleKeys.dbgTabLiveLog.tr),
              ],
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      TabBarView(
                        controller: _tabs,
                        children: [
                          _buildServicesTab(),
                          _buildLogsTab(),
                        ],
                      ),
                      if (!_sendPanelOpen)
                        Positioned.fill(
                          child: DraggableSendFab(
                            label: LocaleKeys.dbgSend.tr,
                            heroTag: 'peripheral_custom_send_fab',
                            initialOffset: _mgr.sendFabOffset,
                            onOffsetChanged: (o) {
                              _mgr.sendFabOffset = o;
                            },
                            onPressed: () =>
                                setState(() => _sendPanelOpen = true),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_sendPanelOpen)
                  _KeyboardBottomLift(child: _buildSendPanel()),
              ],
            ),
    );
  }

  Widget _buildServicesTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Text(
          LocaleKeys.dbgSimCustomPageHint.tr,
          style: const TextStyle(
            color: DebuggerTheme.textSecondary,
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _configNameCtrl,
          enabled: !_advertising && !_busy,
          decoration: InputDecoration(
            labelText: LocaleKeys.dbgSimCustomConfigName.tr,
            border: const OutlineInputBorder(),
            filled: true,
            fillColor: Colors.white,
          ),
          onEditingComplete: () {
            _persist();
            FocusScope.of(context).unfocus();
          },
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _bleNameCtrl,
          enabled: !_advertising && !_busy,
          decoration: InputDecoration(
            labelText: LocaleKeys.dbgSimCustomBleName.tr,
            border: const OutlineInputBorder(),
            filled: true,
            fillColor: Colors.white,
          ),
          onEditingComplete: () {
            _persist();
            FocusScope.of(context).unfocus();
          },
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy ? null : _toggleAdv,
          icon: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Icon(_advertising ? Icons.stop : Icons.sensors),
          label: Text(
            _advertising
                ? LocaleKeys.dbgStopAdvertising.tr
                : LocaleKeys.dbgStartAdvertising.tr,
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Text(
              LocaleKeys.dbgServicesTitle.tr,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Spacer(),
            if (!_advertising)
              TextButton.icon(
                onPressed: _addService,
                icon: const Icon(Icons.add),
                label: Text(LocaleKeys.dbgAddService.tr),
              ),
          ],
        ),
        for (final s in _profile.services)
          Card(
            child: ExpansionTile(
              title: Text(s.uuid, style: const TextStyle(fontSize: 13)),
              subtitle: Text(
                LocaleKeys.dbgCharCount.trParams({
                  'n': '${s.characteristics.length}',
                }),
              ),
              trailing: _advertising
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        _profile.services.remove(s);
                        await _persist();
                        setState(() {});
                      },
                    ),
              children: [
                for (final c in s.characteristics)
                  _buildCharTile(c, s),
                if (!_advertising)
                  TextButton(
                    onPressed: () async {
                      s.characteristics.add(
                        PeripheralCharConfig(
                          uuid:
                              '0000FFF${s.characteristics.length + 1}-0000-1000-8000-00805F9B34FB',
                          readValue: 'Hello',
                          readFormat: 'ascii',
                          notifyValue: 'Hello',
                          notifyFormat: 'ascii',
                        ),
                      );
                      await _persist();
                      setState(() {});
                    },
                    child: Text(LocaleKeys.dbgAddChar.tr),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 72),
      ],
    );
  }

  Widget _buildCharTile(PeripheralCharConfig c, PeripheralServiceConfig s) {
    final selected = _mgr.notifyCharUuid != null &&
        _profile.findChar(_mgr.notifyCharUuid!) == c;
    return ListTile(
      title: Text(c.uuid, style: const TextStyle(fontSize: 12)),
      subtitle: Text(
        [
          if (c.readable) 'R(${c.readFormat}): ${c.readValue}',
          if (c.notifiable) 'N(${c.notifyFormat}): ${c.notifyValue}',
          if (c.notifiable && c.notifyAuto)
            LocaleKeys.dbgSimNotifyAutoSummary.trParams({
              'ms': '${c.notifyIntervalMs}',
              'inc': c.notifyAutoInc
                  ? LocaleKeys.dbgSimNotifyAutoIncOn.tr
                  : LocaleKeys.dbgSimNotifyAutoIncOff.tr,
            }),
          if (c.writable) 'W',
        ].join('\n'),
      ),
      isThreeLine: true,
      onTap: _advertising ? null : () => _editChar(c),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (c.notifiable)
            IconButton(
              tooltip: LocaleKeys.dbgSimNotifyTarget.tr,
              onPressed: () => _selectForNotify(c),
              icon: Icon(
                Icons.upload_rounded,
                color: selected
                    ? DebuggerTheme.primary
                    : DebuggerTheme.textSecondary,
              ),
            ),
          if (!_advertising)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: LocaleKeys.dbgDeleteChar.tr,
              onPressed: () async {
                s.characteristics.remove(c);
                await _persist();
                if (mounted) setState(() {});
              },
            ),
        ],
      ),
    );
  }

  Widget _buildLogsTab() {
    return ValueListenableBuilder<int>(
      valueListenable: _filterRevision,
      builder: (context, _, _) {
        final logs = _filteredLogs;
        final mgr = _mgr;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Column(
                children: [
                  TextField(
                    controller: _filter,
                    decoration: InputDecoration(
                      hintText: LocaleKeys.dbgFilterHint.tr,
                      isDense: true,
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                    ),
                    onChanged: (_) => _filterRevision.value++,
                  ),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Text(
                          '${LocaleKeys.dbgDisplayFormat.tr}: ',
                          style: const TextStyle(fontSize: 12),
                        ),
                        DropdownButton<BlePayloadFormat>(
                          value: mgr.displayFormat,
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final f in BlePayloadFormat.values)
                              DropdownMenuItem(
                                value: f,
                                child: Text(BlePayloadCodec.formatLabel(f)),
                              ),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            mgr.displayFormat = v;
                            mgr.touch();
                          },
                        ),
                        const SizedBox(width: 8),
                        _check(
                          LocaleKeys.dbgShowSend.tr,
                          mgr.showSend,
                          (v) {
                            mgr.showSend = v;
                            mgr.touch();
                          },
                        ),
                        _check(
                          LocaleKeys.dbgAutoScroll.tr,
                          mgr.autoScroll,
                          (v) {
                            mgr.autoScroll = v;
                            mgr.touch();
                          },
                        ),
                        _check(
                          LocaleKeys.dbgSimplify.tr,
                          mgr.simplify,
                          (v) {
                            mgr.simplify = v;
                            mgr.touch();
                          },
                        ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => mgr.setPaused(!mgr.paused),
                        icon: Icon(
                          mgr.paused ? Icons.play_arrow : Icons.pause,
                        ),
                        color: DebuggerTheme.primary,
                      ),
                      IconButton(
                        onPressed: mgr.clearIoLogs,
                        icon: const Icon(Icons.delete_outline),
                        color: DebuggerTheme.primary,
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: LocaleKeys.dbgRxStats.trParams({
                                      'p': '${mgr.rxPackets}',
                                      'b': '${mgr.rxBytes}',
                                    }),
                                    style: const TextStyle(
                                      color: Color(0xFF2E7D32),
                                      fontSize: 11,
                                    ),
                                  ),
                                  const TextSpan(text: '  '),
                                  TextSpan(
                                    text: LocaleKeys.dbgTxStats.trParams({
                                      'okp': '${mgr.txOkPackets}',
                                      'okb': '${mgr.txOkBytes}',
                                      'fp': '${mgr.txFailPackets}',
                                      'fb': '${mgr.txFailBytes}',
                                    }),
                                    style: const TextStyle(
                                      color: DebuggerTheme.primary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              LocaleKeys.dbgRxRate5s.trParams({
                                'rx': mgr.rxPerSecondHistory.join(', '),
                                'tx': mgr.txPerSecondHistory.join(', '),
                              }),
                              style: const TextStyle(
                                fontSize: 11,
                                color: DebuggerTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: logs.isEmpty
                  ? Center(child: Text(LocaleKeys.dbgIoLogEmpty.tr))
                  : ListView.builder(
                      controller: _logScroll,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                      itemCount: logs.length,
                      itemBuilder: (_, i) {
                        final e = logs[i];
                        final color = switch (e.kind) {
                          BleLogKind.tx => DebuggerTheme.primary,
                          BleLogKind.rx => const Color(0xFF2E7D32),
                          BleLogKind.sys => DebuggerTheme.textPrimary,
                        };
                        final line =
                            mgr.simplify ? e.text : '${e.ts}> ${e.text}';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            line,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              color: color,
                              fontFamily: 'monospace',
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _check(String label, bool value, ValueChanged<bool> onChanged) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 28,
          height: 28,
          child: Checkbox(
            value: value,
            onChanged: (v) => onChanged(v ?? false),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        Text(label, style: const TextStyle(fontSize: 11)),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildSendPanel() {
    final c = _notifyChar;
    final autoOn = c?.notifyAuto ?? false;
    return Material(
      elevation: 12,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.upload,
                  color: DebuggerTheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 6),
                Text(
                  LocaleKeys.dbgSend.tr,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: LocaleKeys.dbgCollapse.tr,
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    setState(() => _sendPanelOpen = false);
                  },
                  icon: const Icon(Icons.keyboard_arrow_down),
                  color: DebuggerTheme.primary,
                ),
              ],
            ),
            Row(
              children: [
                Text(
                  '${LocaleKeys.dbgDataFormat.tr}: ',
                  style: const TextStyle(fontSize: 13),
                ),
                Expanded(
                  child: TextField(
                    controller: _input,
                    decoration: InputDecoration(
                      hintText: _mgr.sendFormat == BlePayloadFormat.hex
                          ? '11 22 AB'
                          : LocaleKeys.dbgAnyChars.tr,
                      isDense: true,
                      border: const UnderlineInputBorder(),
                    ),
                    onChanged: _onSendInputChanged,
                  ),
                ),
                const SizedBox(width: 8),
                ListenableBuilder(
                  listenable: _input,
                  builder: (context, _) {
                    final canSend =
                        c != null && c.notifiable && _input.text.isNotEmpty;
                    return FilledButton(
                      onPressed: canSend ? _sendOnce : null,
                      style: FilledButton.styleFrom(
                        backgroundColor: DebuggerTheme.primary,
                        disabledBackgroundColor: Colors.grey.shade300,
                        minimumSize: const Size(64, 36),
                      ),
                      child: Text(LocaleKeys.dbgSend.tr),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text(
                    '${LocaleKeys.dbgSendFormat.tr}: ',
                    style: const TextStyle(fontSize: 12),
                  ),
                  DropdownButton<BlePayloadFormat>(
                    value: _mgr.sendFormat,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final f in BlePayloadFormat.values)
                        DropdownMenuItem(
                          value: f,
                          child: Text(
                            f == BlePayloadFormat.ascii
                                ? 'us-ascii'
                                : BlePayloadCodec.formatLabel(f),
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() {
                        _mgr.sendFormat = v;
                        if (v == BlePayloadFormat.hex) {
                          final formatted =
                              BlePayloadCodec.formatHexInput(_input.text);
                          _input.text = formatted;
                          _mgr.inputText = formatted;
                        }
                      });
                    },
                  ),
                ],
              ),
            ),
            Row(
              children: [
                SizedBox(
                  width: 28,
                  height: 28,
                  child: Checkbox(
                    value: autoOn,
                    onChanged: (v) {
                      if (v == null) return;
                      _setAutoNotify(v);
                    },
                  ),
                ),
                GestureDetector(
                  onTap: () => _setAutoNotify(!autoOn),
                  behavior: HitTestBehavior.opaque,
                  child: Text(
                    LocaleKeys.dbgSimNotifyAuto.tr,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  LocaleKeys.dbgDelayMs.tr,
                  style: const TextStyle(fontSize: 13),
                ),
                SizedBox(
                  width: 56,
                  child: TextField(
                    controller: _delayCtrl,
                    enabled: c != null,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 6),
                    ),
                    onChanged: (v) async {
                      final char = _notifyChar;
                      if (char == null) return;
                      final ms = int.tryParse(v.trim()) ?? 1000;
                      char.notifyIntervalMs = ms.clamp(50, 60000);
                      if (char.notifyAuto && _advertising) {
                        await _persist();
                        _mgr.restartSimulationTimer();
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 28,
                  height: 28,
                  child: Checkbox(
                    value: c?.notifyAutoInc ?? false,
                    onChanged: autoOn
                        ? (v) {
                            if (v != null) _setAutoInc(v);
                          }
                        : null,
                  ),
                ),
                Text(
                  LocaleKeys.dbgSimNotifyAutoInc.tr,
                  style: TextStyle(
                    fontSize: 13,
                    color: autoOn
                        ? DebuggerTheme.textPrimary
                        : DebuggerTheme.textSecondary,
                  ),
                ),
              ],
            ),
            if (c != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${LocaleKeys.dbgSimNotifyTarget.tr}: ${c.uuid}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: DebuggerTheme.textSecondary,
                  ),
                ),
              )
            else
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  LocaleKeys.dbgSimSelectNotifyHint.tr,
                  style: const TextStyle(
                    fontSize: 11,
                    color: DebuggerTheme.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _KeyboardBottomLift extends StatelessWidget {
  const _KeyboardBottomLift({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final safe = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset > 0 ? inset : safe),
      child: child,
    );
  }
}
