import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// 一条 BLE AD 结构：[LEN][TYPE][VALUE…]。
class AdvRecord {
  /// 创建 AD 记录。
  const AdvRecord({
    required this.length,
    required this.type,
    required this.value,
  });

  /// AD Length 字段（含 TYPE，不含 LEN 自身）。
  final int length;

  /// AD Type。
  final int type;

  /// AD Value 字节。
  final List<int> value;

  /// `0x01` 形式。
  String get typeHex =>
      '0x${type.toRadixString(16).padLeft(2, '0').toUpperCase()}';

  /// `0xAABB…` 形式。
  String get valueHex {
    if (value.isEmpty) return '-';
    final h = value
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return '0x$h';
  }
}

/// 从 [AdvertisementData] 重建 AD 列表与原始十六进制串（平台通常不给整包 raw）。
class AdvPayloadBuilder {
  /// 禁止实例化；仅提供静态方法。
  AdvPayloadBuilder._();

  /// 从平台解析后的 [AdvertisementData] 近似重建 AD 结构列表。
  static List<AdvRecord> recordsOf(AdvertisementData adv) {
    final out = <AdvRecord>[];

    // Flags（无原生字段时按可连接合成常见值）
    if (adv.connectable) {
      out.add(const AdvRecord(length: 2, type: 0x01, value: [0x06]));
    }

    // Complete Local Name
    if (adv.advName.isNotEmpty) {
      final nameBytes = utf8.encode(adv.advName);
      out.add(
        AdvRecord(
          length: 1 + nameBytes.length,
          type: 0x09,
          value: nameBytes,
        ),
      );
    }

    // Tx Power Level
    final tx = adv.txPowerLevel;
    if (tx != null) {
      out.add(
        AdvRecord(
          length: 2,
          type: 0x0A,
          value: [tx & 0xFF],
        ),
      );
    }

    // Appearance
    final appearance = adv.appearance;
    if (appearance != null) {
      out.add(
        AdvRecord(
          length: 3,
          type: 0x19,
          value: [appearance & 0xFF, (appearance >> 8) & 0xFF],
        ),
      );
    }

    // Service UUIDs
    final u16 = <List<int>>[];
    final u32 = <List<int>>[];
    final u128 = <List<int>>[];
    for (final g in adv.serviceUuids) {
      final s = g.str128.toLowerCase();
      if (s.startsWith('0000') &&
          s.endsWith('-0000-1000-8000-00805f9b34fb')) {
        final hex = s.substring(4, 8);
        final v = int.parse(hex, radix: 16);
        u16.add([v & 0xFF, (v >> 8) & 0xFF]);
      } else if (s.endsWith('-0000-1000-8000-00805f9b34fb') &&
          !s.startsWith('0000')) {
        final hex = s.substring(0, 8);
        final v = int.parse(hex, radix: 16);
        u32.add([
          v & 0xFF,
          (v >> 8) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 24) & 0xFF,
        ]);
      } else {
        u128.add(_uuid128Le(g));
      }
    }
    _addUuidBlock(out, 0x03, u16);
    _addUuidBlock(out, 0x05, u32);
    _addUuidBlock(out, 0x07, u128);

    // Service Data
    for (final e in adv.serviceData.entries) {
      final g = e.key;
      final data = e.value;
      final s = g.str128.toLowerCase();
      if (s.startsWith('0000') &&
          s.endsWith('-0000-1000-8000-00805f9b34fb')) {
        final hex = s.substring(4, 8);
        final v = int.parse(hex, radix: 16);
        final value = <int>[v & 0xFF, (v >> 8) & 0xFF, ...data];
        out.add(AdvRecord(length: 1 + value.length, type: 0x16, value: value));
      } else if (s.endsWith('-0000-1000-8000-00805f9b34fb')) {
        final hex = s.substring(0, 8);
        final v = int.parse(hex, radix: 16);
        final value = <int>[
          v & 0xFF,
          (v >> 8) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 24) & 0xFF,
          ...data,
        ];
        out.add(AdvRecord(length: 1 + value.length, type: 0x20, value: value));
      } else {
        final value = <int>[..._uuid128Le(g), ...data];
        out.add(AdvRecord(length: 1 + value.length, type: 0x21, value: value));
      }
    }

    // Manufacturer Specific Data
    for (final e in adv.manufacturerData.entries) {
      final id = e.key;
      final value = <int>[id & 0xFF, (id >> 8) & 0xFF, ...e.value];
      out.add(AdvRecord(length: 1 + value.length, type: 0xFF, value: value));
    }

    return out;
  }

  /// 将 AD 记录序列为 `0x` + 连续大写十六进制（含 LEN/TYPE/VALUE）。
  static String rawHexOf(List<AdvRecord> records) {
    final bytes = <int>[];
    for (final r in records) {
      bytes.add(r.length & 0xFF);
      bytes.add(r.type & 0xFF);
      bytes.addAll(r.value);
    }
    if (bytes.isEmpty) return '0x';
    final h = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return '0x$h';
  }

  /// 去重指纹（不含 RSSI）；内容相同视为同一组广播。
  static String fingerprintOf(AdvertisementData adv) {
    final b = StringBuffer();
    b.write('n=${adv.advName};');
    b.write('c=${adv.connectable};');
    b.write('tx=${adv.txPowerLevel};');
    b.write('ap=${adv.appearance};');
    final mfgs = adv.manufacturerData.entries.toList()
      ..sort((a, c) => a.key.compareTo(c.key));
    for (final e in mfgs) {
      b.write('m${e.key}=${_bytesHex(e.value)};');
    }
    final sds = adv.serviceData.entries.toList()
      ..sort((a, c) => a.key.str128.compareTo(c.key.str128));
    for (final e in sds) {
      b.write('s${e.key.str128}=${_bytesHex(e.value)};');
    }
    final uuids = adv.serviceUuids.map((u) => u.str128).toList()..sort();
    b.write('u=${uuids.join(',')};');
    return b.toString();
  }

  /// 字节列表转连续小写十六进制（无 `0x` 前缀）。
  static String _bytesHex(List<int> bytes) =>
      bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  /// 将多组 UUID 字节合并为一条 Complete List 类 AD（[type] 为 0x03/05/07）。
  static void _addUuidBlock(
    List<AdvRecord> out,
    int type,
    List<List<int>> parts,
  ) {
    if (parts.isEmpty) return;
    final value = <int>[for (final p in parts) ...p];
    out.add(AdvRecord(length: 1 + value.length, type: type, value: value));
  }

  /// 将 [Guid] 转为 AD 用的 128 位小端字节序。
  static List<int> _uuid128Le(Guid g) {
    final hex = g.str128.replaceAll('-', '');
    final bytes = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return bytes.reversed.toList();
  }
}
