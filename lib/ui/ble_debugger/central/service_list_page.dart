import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';

/// 已连接设备的 GATT 服务列表。
class ServiceListPage extends StatefulWidget {
  /// 创建服务列表页。
  const ServiceListPage({super.key});

  @override
  State<ServiceListPage> createState() => _ServiceListPageState();
}

/// [ServiceListPage] 的状态：发现服务并展示特征入口。
class _ServiceListPageState extends State<ServiceListPage> {
  /// 路由传入的已连接设备。
  BluetoothDevice? _device;

  /// 已发现的 GATT 服务。
  List<BluetoothService> _services = [];

  /// 是否正在 discover。
  bool _loading = true;

  /// 加载失败信息。
  String? _error;

  /// 当前协商到的 MTU（可选展示）。
  int? _mtu;

  @override
  void initState() {
    super.initState();
    final arg = Get.arguments;
    if (arg is BluetoothDevice) {
      _device = arg;
      _load();
    } else {
      _loading = false;
      _error = 'No device';
    }
  }

  /// 发现服务并读取 MTU。
  Future<void> _load() async {
    final device = _device;
    if (device == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final services = await BleManager().discoverServices(device);
      int? mtu;
      try {
        mtu = await device.mtu.first;
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _services = services;
        _mtu = mtu;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    // 离开服务页不断开，便于返回后仍保持连接；用户可手动断开。
    super.dispose();
  }

  /// 断开当前设备并返回上一页。
  Future<void> _disconnect() async {
    await BleManager().disconnect(_device);
    Get.back();
  }

  /// 将特征属性缩写为 R/W/Wnr/N/I 标签串。
  String _props(BluetoothCharacteristic c) {
    final p = c.properties;
    final tags = <String>[];
    if (p.read) tags.add('R');
    if (p.write) tags.add('W');
    if (p.writeWithoutResponse) tags.add('Wnr');
    if (p.notify) tags.add('N');
    if (p.indicate) tags.add('I');
    return tags.join('/');
  }

  @override
  Widget build(BuildContext context) {
    final device = _device;
    return Scaffold(
      appBar: AppBar(
        title: Text(LocaleKeys.dbgServicesTitle.tr),
        actions: [
          if (device != null)
            IconButton(
              tooltip: LocaleKeys.dbgDisconnect.tr,
              onPressed: _disconnect,
              icon: const Icon(Icons.link_off),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (device != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Text(
                          '${device.platformName.isNotEmpty ? device.platformName : device.remoteId.str}'
                          '${_mtu != null ? ' · MTU $_mtu' : ''}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: _services.length,
                        itemBuilder: (context, i) {
                          final s = _services[i];
                          return ExpansionTile(
                            title: Text(s.uuid.str),
                            subtitle: Text(
                              LocaleKeys.dbgCharCount.trParams({
                                'n': '${s.characteristics.length}',
                              }),
                            ),
                            children: [
                              for (final c in s.characteristics)
                                ListTile(
                                  title: Text(c.uuid.str),
                                  subtitle: Text(_props(c)),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () => Get.toNamed(
                                    AppRoutes.bleDebuggerChar,
                                    arguments: c,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
    );
  }
}
