import 'dart:convert';
import 'dart:math';

import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/ble/ble_peripheral_manager.dart';
import 'package:sifli_companion/ble/peripheral/peripheral_presets.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 自定义外围设备条目（可多份保存、分享、导入）。
class CustomPeripheralDevice {
  /// 创建自定义设备。
  CustomPeripheralDevice({
    required this.id,
    required this.name,
    required this.updatedAtMs,
    required this.profile,
  });

  /// 本地唯一 ID。
  final String id;

  /// 列表 / 标题用的配置名称（与 [profile.deviceName] 广播名独立）。
  String name;

  /// 最近修改时间（毫秒时间戳）。
  int updatedAtMs;

  /// GATT / 广播配置。
  PeripheralProfile profile;

  /// 序列化。
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'updatedAtMs': updatedAtMs,
        'profile': profile.toJson(),
      };

  /// 反序列化。
  factory CustomPeripheralDevice.fromJson(Map<String, dynamic> json) {
    final profileJson = json['profile'];
    final profile = profileJson is Map<String, dynamic>
        ? PeripheralProfile.fromJson(profileJson)
        : PeripheralPreset.custom.buildProfile();
    profile.presetId = PeripheralPreset.idName(PeripheralPresetId.custom);
    final name = (json['name'] as String?)?.trim();
    return CustomPeripheralDevice(
      id: json['id'] as String? ?? CustomPeripheralLibrary.newId(),
      name: (name != null && name.isNotEmpty)
          ? name
          : profile.deviceName,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      profile: profile,
    );
  }

  /// 深拷贝（导入时换新 ID 用）。
  CustomPeripheralDevice copyWith({
    String? id,
    String? name,
    int? updatedAtMs,
    PeripheralProfile? profile,
  }) {
    final p = profile ??
        PeripheralProfile.fromJson(
          Map<String, dynamic>.from(this.profile.toJson()),
        );
    return CustomPeripheralDevice(
      id: id ?? this.id,
      name: name ?? this.name,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      profile: p,
    );
  }
}

/// 自定义外围设备库（多设备列表 + 当前选中）。
class CustomPeripheralLibrary {
  /// 分享 / 导入文件标识。
  static const exportType = 'sifli_ble_custom_peripheral';

  /// 分享格式版本。
  static const exportVersion = 1;

  CustomPeripheralLibrary._();

  static final CustomPeripheralLibrary instance = CustomPeripheralLibrary._();

  final List<CustomPeripheralDevice> _devices = [];
  String? _activeId;
  bool _loaded = false;

  /// 设备列表（新→旧）。
  List<CustomPeripheralDevice> get devices => List.unmodifiable(_devices);

  /// 当前选中的自定义设备 ID。
  String? get activeId => _activeId;

  /// 当前选中设备。
  CustomPeripheralDevice? get activeDevice {
    final id = _activeId;
    if (id == null) return null;
    return findById(id);
  }

  /// 按 ID 查找。
  CustomPeripheralDevice? findById(String id) {
    for (final d in _devices) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// 生成本地唯一 ID。
  static String newId() {
    final r = Random();
    return '${DateTime.now().microsecondsSinceEpoch}_${r.nextInt(1 << 30)}';
  }

  /// 从 KV 加载；空库时尝试把当前自定义 profile 迁入。
  Future<void> load() async {
    final raw =
        await CacheData().getString(AppKeys.blePeripheralCustomLibraryKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        _devices
          ..clear()
          ..addAll(
            (map['devices'] as List<dynamic>? ?? []).map(
              (e) => CustomPeripheralDevice.fromJson(
                e as Map<String, dynamic>,
              ),
            ),
          );
        _activeId = map['activeId'] as String?;
        if (_activeId != null && findById(_activeId!) == null) {
          _activeId = _devices.isEmpty ? null : _devices.first.id;
        }
        _sort();
        _loaded = true;
        return;
      } catch (_) {
        // 损坏则重建
      }
    }

    _devices.clear();
    _activeId = null;
    await _migrateFromLegacyProfile();
    _loaded = true;
    await save();
  }

  /// 确保已加载。
  Future<void> ensureLoaded() async {
    if (!_loaded) await load();
  }

  /// 持久化。
  Future<void> save() async {
    final payload = jsonEncode({
      'activeId': _activeId,
      'devices': _devices.map((d) => d.toJson()).toList(),
    });
    await CacheData()
        .setString(AppKeys.blePeripheralCustomLibraryKey, payload);
  }

  /// 创建默认自定义设备并设为当前。
  ///
  /// [name] 为配置名；[bleName] 为广播名，默认 `BLE-Custom`。
  Future<CustomPeripheralDevice> create({
    String? name,
    String? bleName,
  }) async {
    await ensureLoaded();
    final profile = PeripheralPreset.custom.buildProfile();
    if (bleName != null && bleName.trim().isNotEmpty) {
      profile.deviceName = bleName.trim();
    }
    final configName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : _nextDefaultConfigName();
    final device = CustomPeripheralDevice(
      id: newId(),
      name: configName,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      profile: profile,
    );
    _devices.insert(0, device);
    _activeId = device.id;
    await save();
    return device;
  }

  String _nextDefaultConfigName() {
    const prefix = '自定义设备';
    var maxN = 0;
    for (final d in _devices) {
      final m = RegExp(r'^自定义设备\s*(\d+)$').firstMatch(d.name.trim());
      if (m != null) {
        final n = int.tryParse(m.group(1)!) ?? 0;
        if (n > maxN) maxN = n;
      } else if (d.name.trim() == prefix && maxN < 1) {
        maxN = 1;
      }
    }
    return '$prefix ${maxN + 1}';
  }

  /// 更新已有设备（配置名与 BLE 广播名分别保存）。
  Future<void> upsert(CustomPeripheralDevice device) async {
    await ensureLoaded();
    device.profile.presetId =
        PeripheralPreset.idName(PeripheralPresetId.custom);
    final config = device.name.trim();
    device.name = config.isEmpty ? '自定义设备' : config;
    final ble = device.profile.deviceName.trim();
    device.profile.deviceName = ble.isEmpty ? 'BLE-Custom' : ble;
    device.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
    final i = _devices.indexWhere((d) => d.id == device.id);
    if (i >= 0) {
      _devices[i] = device;
    } else {
      _devices.insert(0, device);
    }
    _activeId = device.id;
    _sort();
    await save();
  }

  /// 设为当前选中。
  Future<void> setActive(String id) async {
    await ensureLoaded();
    if (findById(id) == null) return;
    _activeId = id;
    await save();
  }

  /// 删除；若删的是当前则改选第一项。
  Future<void> delete(String id) async {
    await ensureLoaded();
    _devices.removeWhere((d) => d.id == id);
    if (_activeId == id) {
      _activeId = _devices.isEmpty ? null : _devices.first.id;
    }
    await save();
  }

  /// 导出单设备为可分享 JSON 文本。
  String exportDeviceJson(CustomPeripheralDevice device) {
    return const JsonEncoder.withIndent('  ').convert({
      'type': exportType,
      'version': exportVersion,
      'device': device.toJson(),
    });
  }

  /// 从分享 JSON / 纯 profile JSON 导入；返回新建设备。
  ///
  /// 支持：
  /// - `{ type, version, device }` 分享包
  /// - `{ devices: [...] }` 库片段（取首个）
  /// - 直接的 `PeripheralProfile` / `CustomPeripheralDevice` JSON
  Future<CustomPeripheralDevice> importFromJsonText(String raw) async {
    await ensureLoaded();
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw FormatException('empty');
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('not_object');
    }

    CustomPeripheralDevice? parsed;
    final type = decoded['type'] as String?;
    if (type == exportType && decoded['device'] is Map<String, dynamic>) {
      parsed = CustomPeripheralDevice.fromJson(
        decoded['device'] as Map<String, dynamic>,
      );
    } else if (decoded['devices'] is List) {
      final list = decoded['devices'] as List;
      if (list.isEmpty) throw FormatException('empty_list');
      parsed = CustomPeripheralDevice.fromJson(
        list.first as Map<String, dynamic>,
      );
    } else if (decoded['profile'] is Map<String, dynamic> ||
        decoded['id'] is String) {
      parsed = CustomPeripheralDevice.fromJson(decoded);
    } else if (decoded['deviceName'] is String ||
        decoded['services'] is List) {
      final profile = PeripheralProfile.fromJson(decoded);
      profile.presetId = PeripheralPreset.idName(PeripheralPresetId.custom);
      parsed = CustomPeripheralDevice(
        id: newId(),
        name: profile.deviceName,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        profile: profile,
      );
    }

    if (parsed == null) {
      throw FormatException('unsupported');
    }

    // 导入一律换新 ID，避免覆盖本地同 ID 条目
    final imported = parsed.copyWith(
      id: newId(),
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    imported.profile.presetId =
        PeripheralPreset.idName(PeripheralPresetId.custom);
    _devices.insert(0, imported);
    _activeId = imported.id;
    await save();
    return imported;
  }

  Future<void> _migrateFromLegacyProfile() async {
    final raw =
        await CacheData().getString(AppKeys.blePeripheralProfileKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final profile =
          PeripheralProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (PeripheralPreset.parseId(profile.presetId) !=
          PeripheralPresetId.custom) {
        return;
      }
      final device = CustomPeripheralDevice(
        id: newId(),
        name: profile.deviceName,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        profile: profile,
      );
      _devices.add(device);
      _activeId = device.id;
    } catch (_) {}
  }

  void _sort() {
    _devices.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
  }
}
