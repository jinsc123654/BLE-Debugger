import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 已隐藏设备列表，可取消隐藏。
class HiddenDevicesPage extends StatefulWidget {
  /// 创建隐藏设备页。
  const HiddenDevicesPage({super.key});

  @override
  State<HiddenDevicesPage> createState() => _HiddenDevicesPageState();
}

/// [HiddenDevicesPage] 的状态：从 KV 加载隐藏 id 列表并支持取消隐藏。
class _HiddenDevicesPageState extends State<HiddenDevicesPage> {
  /// 已隐藏设备 remoteId 列表。
  List<String> _ids = [];

  /// 是否仍在加载 KV。
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 从缓存读取隐藏设备 id。
  Future<void> _load() async {
    final list =
        await CacheData().getStringList(AppKeys.bleHiddenDevicesKey) ?? [];
    if (!mounted) return;
    setState(() {
      _ids = List.of(list);
      _loading = false;
    });
  }

  /// 取消隐藏单个设备并写回 KV。
  Future<void> _unhide(String id) async {
    _ids.remove(id);
    await CacheData().setStringList(AppKeys.bleHiddenDevicesKey, _ids);
    setState(() {});
  }

  /// 清空全部隐藏设备。
  Future<void> _clearAll() async {
    _ids.clear();
    await CacheData().setStringList(AppKeys.bleHiddenDevicesKey, _ids);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(LocaleKeys.dbgHiddenTitle.tr),
        actions: [
          if (_ids.isNotEmpty)
            TextButton(
              onPressed: _clearAll,
              child: Text(LocaleKeys.dbgUnhideAll.tr),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _ids.isEmpty
              ? Center(child: Text(LocaleKeys.dbgHiddenEmpty.tr))
              : ListView.separated(
                  itemCount: _ids.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final id = _ids[i];
                    return ListTile(
                      title: Text(id),
                      trailing: TextButton(
                        onPressed: () => _unhide(id),
                        child: Text(LocaleKeys.dbgUnhide.tr),
                      ),
                    );
                  },
                ),
    );
  }
}
