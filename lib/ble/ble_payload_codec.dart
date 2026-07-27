import 'dart:convert';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

/// 收发载荷显示/编码格式。
enum BlePayloadFormat {
  /// 十六进制（空格分隔）。
  hex,

  /// ASCII（不可打印字符用 `.`）。
  ascii,

  /// UTF-8。
  utf8,

  /// GBK。
  gbk,
}

/// 换行符配置。
enum BleLineEnding {
  /// 不附加换行。
  none,

  /// `\n`（LF）。
  lf,

  /// `\r\n`（CRLF）。
  crlf,

  /// `\r`（CR）。
  cr,
}

/// BLE 载荷编解码与换行符工具。
class BlePayloadCodec {
  /// 禁止实例化；仅提供静态方法。
  BlePayloadCodec._();

  /// 将字节按 [format] 解码为可读字符串。
  static String decode(List<int> bytes, BlePayloadFormat format) {
    if (bytes.isEmpty) return '';
    switch (format) {
      case BlePayloadFormat.hex:
        return bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(' ')
            .toUpperCase();
      case BlePayloadFormat.ascii:
        return String.fromCharCodes(
          bytes.map((b) => (b >= 0x20 && b <= 0x7e) ? b : 0x2e),
        );
      case BlePayloadFormat.utf8:
        try {
          return utf8.decode(bytes, allowMalformed: true);
        } catch (_) {
          return String.fromCharCodes(bytes);
        }
      case BlePayloadFormat.gbk:
        try {
          return gbk_bytes.decode(bytes);
        } catch (_) {
          return decode(bytes, BlePayloadFormat.hex);
        }
    }
  }

  /// 将用户输入按 [format] 编码为字节；失败返回 `null`。
  ///
  /// Hex：忽略空格/冒号/逗号；奇数个半字节时在**最后一个半字节前补 0**
  ///（例如 `11111` → `11 11 01`）。
  static Uint8List? encode(String text, BlePayloadFormat format) {
    final trimmed = text;
    try {
      switch (format) {
        case BlePayloadFormat.hex:
          var cleaned = trimmed.replaceAll(RegExp(r'[\s,:]'), '');
          cleaned = cleaned.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
          if (cleaned.isEmpty) return Uint8List(0);
          if (cleaned.length.isOdd) {
            // 11111 → 1111 + 0 + 1 → 11 11 01
            cleaned = '${cleaned.substring(0, cleaned.length - 1)}0'
                '${cleaned[cleaned.length - 1]}';
          }
          final out = <int>[];
          for (var i = 0; i < cleaned.length; i += 2) {
            final byte = int.tryParse(cleaned.substring(i, i + 2), radix: 16);
            if (byte == null) return null;
            out.add(byte);
          }
          return Uint8List.fromList(out);
        case BlePayloadFormat.ascii:
          // Latin-1：一字一字节。勿用 utf8.encode，否则 >0x7F 会扩成 C2/C3
          // 多字节，外围自增时载荷会指数膨胀直至 OOM。
          return Uint8List.fromList([
            for (final u in trimmed.codeUnits) u & 0xFF,
          ]);
        case BlePayloadFormat.utf8:
          return Uint8List.fromList(utf8.encode(trimmed));
        case BlePayloadFormat.gbk:
          return Uint8List.fromList(gbk_bytes.encode(trimmed));
      }
    } catch (_) {
      return null;
    }
  }

  /// 输入框用：只保留 Hex 字符并每两字节插入空格（如 `11111` → `11 11 1`）。
  static String formatHexInput(String input) {
    final cleaned =
        input.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toUpperCase();
    if (cleaned.isEmpty) return '';
    final buf = StringBuffer();
    for (var i = 0; i < cleaned.length; i++) {
      if (i > 0 && i.isEven) buf.write(' ');
      buf.write(cleaned[i]);
    }
    return buf.toString();
  }

  /// 将「已输入的 Hex 半字节个数」映射到格式化串中的光标位置。
  static int hexCaretForDigitCount(String formatted, int digitCount) {
    if (digitCount <= 0) return 0;
    var seen = 0;
    for (var i = 0; i < formatted.length; i++) {
      final c = formatted.codeUnitAt(i);
      final isHex = (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x46) ||
          (c >= 0x61 && c <= 0x66);
      if (!isHex) continue;
      seen++;
      if (seen >= digitCount) return i + 1;
    }
    return formatted.length;
  }

  /// 附加换行符；[ending] 为 [BleLineEnding.none] 时原样返回。
  static Uint8List appendLineEnding(Uint8List data, BleLineEnding ending) {
    final suffix = switch (ending) {
      BleLineEnding.none => const <int>[],
      BleLineEnding.lf => const <int>[0x0a],
      BleLineEnding.crlf => const <int>[0x0d, 0x0a],
      BleLineEnding.cr => const <int>[0x0d],
    };
    if (suffix.isEmpty) return data;
    return Uint8List.fromList([...data, ...suffix]);
  }

  /// 从 KV 字符串解析换行符。
  static BleLineEnding lineEndingFromKey(String? key) {
    return switch (key) {
      'lf' => BleLineEnding.lf,
      'crlf' => BleLineEnding.crlf,
      'cr' => BleLineEnding.cr,
      _ => BleLineEnding.none,
    };
  }

  /// 换行符存 KV 用字符串。
  static String lineEndingToKey(BleLineEnding ending) {
    return switch (ending) {
      BleLineEnding.none => 'none',
      BleLineEnding.lf => 'lf',
      BleLineEnding.crlf => 'crlf',
      BleLineEnding.cr => 'cr',
    };
  }

  /// UI 展示用短标签（Hex / ASCII / UTF-8 / GBK）。
  static String formatLabel(BlePayloadFormat format) {
    return switch (format) {
      BlePayloadFormat.hex => 'Hex',
      BlePayloadFormat.ascii => 'ASCII',
      BlePayloadFormat.utf8 => 'UTF-8',
      BlePayloadFormat.gbk => 'GBK',
    };
  }
}
