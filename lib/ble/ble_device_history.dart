import 'dart:convert';

import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 历史连接设备条目（含展示用的配置快照字段）。
class BleHistoryEntry {
  /// 创建历史设备条目。
  BleHistoryEntry({
    required this.id,
    required this.name,
    required this.lastConnectedAtMs,
    this.mtu,
    this.format,
    this.sendFormat,
    this.writeMode,
    this.notifyUuids = const [],
    this.writeCharUuid,
  });

  /// 设备 remoteId。
  final String id;

  /// 展示用设备名（空则回退为 id）。
  final String name;

  /// 上次连接成功时间（毫秒时间戳）。
  final int lastConnectedAtMs;

  /// 偏好 MTU；未配置时为 null。
  final int? mtu;

  /// 显示解码格式键（兼容旧 `bleFormat` 前缀）。
  final String? format;

  /// 发送编码格式键。
  final String? sendFormat;

  /// 写入模式键。
  final String? writeMode;

  /// 曾开启 notify 的特征 UUID 列表。
  final List<String> notifyUuids;

  /// 上次选用的写入特征 UUID。
  final String? writeCharUuid;

  /// 序列化为持久化 JSON（仅 id/name/时间；偏好另存 KV）。
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lastConnectedAtMs': lastConnectedAtMs,
      };

  /// 从 JSON 创建条目；缺字段时用空串或 0。
  factory BleHistoryEntry.fromJson(Map<String, dynamic> json) {
    return BleHistoryEntry(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      lastConnectedAtMs: json['lastConnectedAtMs'] as int? ?? 0,
    );
  }
}

/// 历史设备 KV 管理：列表 + 按设备配置清理。
class BleDeviceHistory {
  /// 返回单例。
  factory BleDeviceHistory() => _instance;

  static final BleDeviceHistory _instance = BleDeviceHistory._();

  /// 创建内部单例实例。
  BleDeviceHistory._();

  /// 连接成功后写入/更新历史。
  Future<void> upsert({
    required String id,
    required String name,
  }) async {
    final list = await _loadRaw();
    list.removeWhere((e) => e.id == id);
    list.insert(
      0,
      BleHistoryEntry(
        id: id,
        name: name.isNotEmpty ? name : id,
        lastConnectedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    // 最多保留 50 条
    while (list.length > 50) {
      final removed = list.removeLast();
      await _clearDevicePrefs(removed.id);
    }
    await _saveRaw(list);
  }

  /// 仅加载 id → 上次连接时间（扫描列表排序 / 标记用）。
  Future<Map<String, int>> lastConnectedMap() async {
    final list = await _loadRaw();
    return {
      for (final e in list) e.id: e.lastConnectedAtMs,
    };
  }

  /// 加载历史并附带各设备配置。
  Future<List<BleHistoryEntry>> loadWithPrefs() async {
    final list = await _loadRaw();
    final out = <BleHistoryEntry>[];
    for (final e in list) {
      final mtu = await CacheData().getInt('${AppKeys.bleMtuPrefix}${e.id}');
      final display = await CacheData()
              .getString('${AppKeys.bleDisplayFormatPrefix}${e.id}') ??
          await CacheData().getString('${AppKeys.bleFormatPrefix}${e.id}');
      final send =
          await CacheData().getString('${AppKeys.bleSendFormatPrefix}${e.id}');
      final writeMode =
          await CacheData().getString('${AppKeys.bleWriteModePrefix}${e.id}');
      final notify =
          await CacheData().getStringList('${AppKeys.bleNotifyPrefix}${e.id}') ??
              [];
      final writeChar =
          await CacheData().getString('${AppKeys.bleWriteCharPrefix}${e.id}');
      out.add(
        BleHistoryEntry(
          id: e.id,
          name: e.name,
          lastConnectedAtMs: e.lastConnectedAtMs,
          mtu: mtu,
          format: display,
          sendFormat: send,
          writeMode: writeMode,
          notifyUuids: notify,
          writeCharUuid: writeChar,
        ),
      );
    }
    return out;
  }

  /// 删除单台设备历史及其全部偏好配置。
  Future<void> remove(String id) async {
    final list = await _loadRaw();
    list.removeWhere((e) => e.id == id);
    await _saveRaw(list);
    await _clearDevicePrefs(id);
  }

  /// 清空全部历史与偏好。
  Future<void> clearAll() async {
    final list = await _loadRaw();
    for (final e in list) {
      await _clearDevicePrefs(e.id);
    }
    await CacheData().setString(AppKeys.bleHistoryKey, '[]');
    await CacheData().remove(AppKeys.lastBleDeviceIdKey);
  }

  /// 删除该设备相关的 MTU/格式/notify/发送历史等 KV。
  Future<void> _clearDevicePrefs(String id) async {
    final cache = CacheData();
    await cache.remove('${AppKeys.bleMtuPrefix}$id');
    await cache.remove('${AppKeys.bleDisplayFormatPrefix}$id');
    await cache.remove('${AppKeys.bleSendFormatPrefix}$id');
    await cache.remove('${AppKeys.bleFormatPrefix}$id');
    await cache.remove('${AppKeys.bleWriteModePrefix}$id');
    await cache.remove('${AppKeys.bleNotifyPrefix}$id');
    await cache.remove('${AppKeys.bleWriteCharPrefix}$id');
    await cache.remove('${AppKeys.bleSendHistoryPrefix}$id');
  }

  /// 从 KV 加载历史列表；损坏或空则返回空列表。
  Future<List<BleHistoryEntry>> _loadRaw() async {
    final raw = await CacheData().getString(AppKeys.bleHistoryKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => BleHistoryEntry.fromJson(e as Map<String, dynamic>))
          .where((e) => e.id.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// 将历史列表写入 KV。
  Future<void> _saveRaw(List<BleHistoryEntry> list) async {
    await CacheData().setString(
      AppKeys.bleHistoryKey,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }
}
