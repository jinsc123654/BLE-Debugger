import 'dart:convert';
import 'dart:typed_data';

/// Companion FS（BLE MTP）协议常量与编解码。
///
/// 权威实现：`esp_epd/components/ble_transfer`（含 `ble_transfer.hpp` /
/// `server.cpp`）与 `04_test/scripts/ble_fs_transfer.py`。
///
/// 通道（服务 0xFF10）：
/// - 0xFF15 FS Command：`[cmd:1][tid:1][payload...]`
/// - 0xFF16 FS Data：`[cmd:1][tid:1][flags:1][status:1][seq:2][len:2][payload...]`
///
/// 所有特征都要求加密链路（设备侧先配对再访问）。
abstract class CompanionFs {
  /// FS 服务短 UUID。
  static const int serviceUuid = 0xFF10;

  /// FS Command 特征短 UUID（App → 设备 Write/WriteNoRsp）。
  static const int commandUuid = 0xFF15;

  /// FS Data 特征短 UUID（双向 Write/WriteNoRsp + Notify）。
  static const int dataUuid = 0xFF16;

  /// App 请求的 ATT MTU。
  static const int desiredMtu = 247;

  /// FS Command 帧头长度。
  static const int commandHeaderLen = 2;

  /// FS Data 帧头长度。
  static const int dataHeaderLen = 8;

  /// 单帧长度上限（与固件 `kMaxFrame` 一致）。
  static const int maxFrame = 512;

  /// 单帧 payload 上限（`maxFrame - 8`）。
  static const int maxFramePayload = maxFrame - dataHeaderLen;

  /// 单条命令的总超时。
  static const Duration commandTimeout = Duration(seconds: 20);

  /// 首帧看门狗：超过该时间没有收到任何 FS Data 就补写一次 CCCD。
  static const Duration firstFrameTimeout = Duration(seconds: 3);

  // —— 命令字 ——
  /// 查询文件系统容量（固件返回 EOPNOTSUPP）。
  static const int statfs = 0x01;

  /// 分页列目录。
  static const int list = 0x02;

  /// 查询路径类型 / 大小 / mtime。
  static const int stat = 0x03;

  /// 按 offset / len 读取文件。
  static const int read = 0x04;

  /// 打开上传会话（可续传）。
  static const int writeOpen = 0x07;

  /// 上传数据分片（走 0xFF16，无响应）。
  static const int writeData = 0x08;

  /// 校验整文件 CRC 并提交。
  static const int writeClose = 0x09;

  /// 删除文件 / 空目录（并清理 `.part`）。
  static const int delete = 0x0A;

  /// 创建目录。
  static const int mkdir = 0x0B;

  /// 重命名 / 移动（并同步 `.part`）。
  static const int rename = 0x0C;

  // —— FS Data flags ——
  /// 本帧是事务最后一帧。
  static const int flagLast = 1 << 0;

  /// 本帧携带错误状态。
  static const int flagError = 1 << 1;

  /// 请求对端 ACK（保留位）。
  static const int flagAckRequest = 1 << 2;

  // —— WRITE_OPEN / READ flags ——
  /// WRITE_OPEN：保留已有 `.part` 并从其长度续传。
  static const int writeFlagResume = 1 << 0;

  /// WRITE_OPEN：RLE 压缩（固件暂不支持）。
  static const int writeFlagRle = 1 << 1;

  /// READ：RLE 压缩（固件暂不支持）。
  static const int readFlagRle = 1 << 0;

  // —— 目录项类型 ——
  /// 普通文件。
  static const int entryFile = 0;

  /// 目录。
  static const int entryDir = 1;

  /// 小端 u16。
  static Uint8List u16(int value) =>
      Uint8List.fromList(<int>[value & 0xFF, (value >> 8) & 0xFF]);

  /// 小端 u32。
  static Uint8List u32(int value) => Uint8List.fromList(<int>[
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ]);

  /// 从 [data] 的 [offset] 读小端 u16。
  static int readU16(List<int> data, [int offset = 0]) =>
      data[offset] | (data[offset + 1] << 8);

  /// 从 [data] 的 [offset] 读小端 u32。
  static int readU32(List<int> data, [int offset = 0]) =>
      data[offset] |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24);

  /// 协议版本特征短 UUID（Read，2 B 小端，当前 0x0008）。
  static const int protoVersionUuid = 0xFF11;

  /// 设备状态特征短 UUID（Read + Notify，30 B 小端）。
  static const int statusUuid = 0xFF12;

  /// 0xFF12 基础状态长度（flags/battery/ctrl/storage/uptime/gnss）。
  static const int statusBaseLen = 16;

  /// 0xFF12 中 Classic BD_ADDR 的长度。
  static const int statusAddrLen = 6;

  /// 0xFF12 Mesh 尾段长度。
  static const int statusMeshLen = 8;

  /// 0xFF12 Mesh 尾段起始偏移（16 + 6）。
  static const int statusMeshOffset = statusBaseLen + statusAddrLen;

  /// 0xFF12 线上总长度。
  static const int statusWireLen = statusMeshOffset + statusMeshLen;

  /// Companion FS 使用的 CRC32：反射多项式 0xEDB88320、初值 0、无最终异或。
  ///
  /// 与固件 `crc32_update()` / NuttX `crc32part(..., 0)` 一致：
  /// `crc32Part(utf8.encode('123456789')) == 0x2DFD2D88`。
  static int crc32Part(List<int> data, [int crc = 0]) {
    var value = crc & 0xFFFFFFFF;
    for (final byte in data) {
      value ^= byte & 0xFF;
      for (var i = 0; i < 8; i++) {
        if ((value & 1) != 0) {
          value = (value >> 1) ^ 0xEDB88320;
        } else {
          value >>= 1;
        }
      }
    }
    return value & 0xFFFFFFFF;
  }

  /// 设备上 `.part` 的前缀（长度 [offset] + CRC [partCrc]）是否就是 [data] 的前缀。
  ///
  /// WRITE_OPEN 返回的 offset/crc 来自设备侧已写内容；若与本地文件前缀不符，
  /// 继续续传会在 WRITE_CLOSE 因整文件 CRC 不匹配失败（正 errno 5）。
  static bool resumePrefixMatches(List<int> data, int offset, int partCrc) {
    if (offset <= 0) return true;
    if (offset > data.length) return false;
    return crc32Part(data.sublist(0, offset)) == (partCrc & 0xFFFFFFFF);
  }

  /// 转成线上相对路径：根为空串；去掉误传的 `/mnt/lfs` 与开头 `/`。
  static String wirePath(String path) {
    var value = path.trim();
    if (value.startsWith('/mnt/lfs')) {
      value = value.substring('/mnt/lfs'.length);
    }
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    if (value == '.') return '';
    return value;
  }

  /// 相对路径拼接。
  static String joinRel(String dir, String name) {
    final base = wirePath(dir);
    if (base.isEmpty) return name;
    return '$base/$name';
  }

  /// 上一级相对路径（根仍返回空串）。
  static String parentRel(String dir) {
    final base = wirePath(dir);
    if (base.isEmpty) return '';
    final index = base.lastIndexOf('/');
    if (index <= 0) return '';
    return base.substring(0, index);
  }

  /// 界面展示路径（根显示为 `/`）。
  static String displayPath(String dir) {
    final base = wirePath(dir);
    return base.isEmpty ? '/' : '/$base';
  }

  /// 正 errno 的符号名（协议 status 原样透传）。
  static String errnoName(int status) {
    return switch (status) {
      1 => 'EPERM',
      2 => 'ENOENT',
      5 => 'EIO',
      9 => 'EBADF',
      13 => 'EACCES',
      16 => 'EBUSY',
      17 => 'EEXIST',
      21 => 'EISDIR',
      22 => 'EINVAL',
      28 => 'ENOSPC',
      38 => 'ENOSYS',
      39 => 'ENOTEMPTY',
      95 => 'EOPNOTSUPP',
      _ => 'errno',
    };
  }

  /// 把路径编码为 UTF-8 字节（协议路径均为 UTF-8）。
  static Uint8List pathBytes(String path) =>
      Uint8List.fromList(utf8.encode(wirePath(path)));
}

/// 一帧 `0xFF16` FS Data。
class CompanionFsFrame {
  /// 创建帧。
  const CompanionFsFrame({
    required this.cmd,
    required this.tid,
    required this.flags,
    required this.status,
    required this.seq,
    required this.payload,
  });

  /// 回显的请求命令字。
  final int cmd;

  /// 事务 id。
  final int tid;

  /// flags：bit0 LAST、bit1 ERR、bit2 ACK_REQ。
  final int flags;

  /// 0 表示成功，否则为正 errno。
  final int status;

  /// 事务内分片序号（从 0 开始）。
  final int seq;

  /// 本帧 payload。
  final Uint8List payload;

  /// 是否事务最后一帧。
  bool get isLast => (flags & CompanionFs.flagLast) != 0;

  /// 是否错误帧。
  bool get isErr => (flags & CompanionFs.flagError) != 0;

  /// 解析 8 字节头；长度不符时抛 [FormatException]。
  static CompanionFsFrame parse(List<int> data) {
    if (data.length < CompanionFs.dataHeaderLen) {
      throw FormatException('FS 帧短于 ${CompanionFs.dataHeaderLen} 字节');
    }
    final length = CompanionFs.readU16(data, 6);
    final end = CompanionFs.dataHeaderLen + length;
    if (data.length < end) {
      throw FormatException(
        'FS 帧 payload 截断：声明 $length，实际 ${data.length - CompanionFs.dataHeaderLen}',
      );
    }
    return CompanionFsFrame(
      cmd: data[0],
      tid: data[1],
      flags: data[2],
      status: data[3],
      seq: CompanionFs.readU16(data, 4),
      payload: Uint8List.fromList(data.sublist(CompanionFs.dataHeaderLen, end)),
    );
  }
}

/// 0xFF12 Device Status 的解析结果（30 B 小端）。
///
/// 线上布局（见板端 `companion_proto.h` / `status_pack()`）：
/// - `[0..1]` flags（u16，COMPANION_STATUS_*）
/// - `[2]` battery_pct（0..100，0xFF 未知）
/// - `[3]` last_ctrl_op
/// - `[4..7]` storage_free_kb（0 表示未知）
/// - `[8..11]` uptime_sec
/// - `[12..15]` gnss_rx_count
/// - `[16..21]` Classic BD_ADDR（LSB first）
/// - `[22]` switch_on、`[23]` lamp_on、
///   `[24..25]` switch_lightness、`[26..27]` lamp_lightness、
///   `[28..29]` mesh seq（均小端）
///
/// 旧固件只发前 16/22 字节：缺失的尾段字段为 null，界面据此降级显示。
class CompanionDeviceStatus {
  /// 创建解析结果。
  const CompanionDeviceStatus({
    required this.raw,
    required this.flags,
    required this.batteryPct,
    required this.lastCtrlOp,
    required this.storageFreeKb,
    required this.uptimeSec,
    required this.gnssRxCount,
    this.bdAddr,
    this.switchOn,
    this.lampOn,
    this.switchLightness,
    this.lampLightness,
    this.meshSeq,
  });

  /// 原始字节（最长 30 B）。
  final Uint8List raw;

  /// COMPANION_STATUS_* 位图。
  final int flags;

  /// 电量百分比；[batteryKnown] 为 false 时无意义。
  final int batteryPct;

  /// 最近一次 Control 操作码回显。
  final int lastCtrlOp;

  /// 空闲 KiB；[storageKnown] 为 false 时无意义。
  final int storageFreeKb;

  /// 设备运行秒数。
  final int uptimeSec;

  /// 收到的手机定位写次数。
  final int gnssRxCount;

  /// Classic BD_ADDR（大写、MSB 在前）；不足 22 B 时为 null。
  final String? bdAddr;

  /// Mesh 开关节点 OnOff；无尾段时为 null。
  final int? switchOn;

  /// Mesh 灯节点 OnOff；无尾段时为 null。
  final int? lampOn;

  /// Mesh 开关节点 present lightness；无尾段时为 null。
  final int? switchLightness;

  /// Mesh 灯节点 present lightness；无尾段时为 null。
  final int? lampLightness;

  /// Mesh 状态变化序号；无尾段时为 null。
  final int? meshSeq;

  /// 电量是否已知（0xFF 表示未知）。
  bool get batteryKnown => batteryPct != 0xFF;

  /// 空闲容量是否已知（0 表示固件未统计）。
  bool get storageKnown => storageFreeKb != 0;

  /// 是否带 BD_ADDR。
  bool get hasAddr => bdAddr != null;

  /// 是否带 Mesh 尾段。
  bool get hasMesh => meshSeq != null;

  /// 解析 0xFF12 值；不足 16 B 时返回 null（界面直接显示 hex）。
  static CompanionDeviceStatus? tryParse(List<int> data) {
    if (data.length < CompanionFs.statusBaseLen) return null;
    final raw = Uint8List.fromList(data);
    String? addr;
    if (raw.length >= CompanionFs.statusBaseLen + CompanionFs.statusAddrLen) {
      final bytes = <String>[];
      for (var i = CompanionFs.statusAddrLen - 1; i >= 0; i--) {
        bytes.add(
          raw[CompanionFs.statusBaseLen + i]
              .toRadixString(16)
              .padLeft(2, '0')
              .toUpperCase(),
        );
      }
      addr = bytes.join(':');
    }
    final meshOffset = CompanionFs.statusMeshOffset;
    final hasMesh = raw.length >= CompanionFs.statusWireLen;
    return CompanionDeviceStatus(
      raw: raw,
      flags: CompanionFs.readU16(raw, 0),
      batteryPct: raw[2],
      lastCtrlOp: raw[3],
      storageFreeKb: CompanionFs.readU32(raw, 4),
      uptimeSec: CompanionFs.readU32(raw, 8),
      gnssRxCount: CompanionFs.readU32(raw, 12),
      bdAddr: addr,
      switchOn: hasMesh ? raw[meshOffset] : null,
      lampOn: hasMesh ? raw[meshOffset + 1] : null,
      switchLightness: hasMesh
          ? CompanionFs.readU16(raw, meshOffset + 2)
          : null,
      lampLightness: hasMesh ? CompanionFs.readU16(raw, meshOffset + 4) : null,
      meshSeq: hasMesh ? CompanionFs.readU16(raw, meshOffset + 6) : null,
    );
  }
}

/// LIST / STAT 返回的文件或目录条目。
class CompanionFsEntry {
  /// 创建条目。
  const CompanionFsEntry({
    required this.type,
    required this.size,
    required this.mtime,
    required this.name,
  });

  /// 0 = 文件，1 = 目录。
  final int type;

  /// 字节数（目录为 0）。
  final int size;

  /// POSIX mtime（秒）；0 表示设备未提供。
  final int mtime;

  /// 名称（不含路径）。
  final String name;

  /// 是否目录。
  bool get isDir => type == CompanionFs.entryDir;

  /// 解析 LIST 的多帧拼接 payload：
  /// `[type:1][size:4][mtime:4][name_len:1][name...]` 循环。
  static List<CompanionFsEntry> parseList(List<int> payload) {
    final entries = <CompanionFsEntry>[];
    var offset = 0;
    while (offset + 10 <= payload.length) {
      final type = payload[offset];
      final size = CompanionFs.readU32(payload, offset + 1);
      final mtime = CompanionFs.readU32(payload, offset + 5);
      final nameLen = payload[offset + 9];
      offset += 10;
      if (offset + nameLen > payload.length) break;
      final name = utf8.decode(
        payload.sublist(offset, offset + nameLen),
        allowMalformed: true,
      );
      offset += nameLen;
      entries.add(
        CompanionFsEntry(type: type, size: size, mtime: mtime, name: name),
      );
    }
    return entries;
  }
}

/// FS 操作失败：设备回正 errno，或本端超时 / 序号错误（status = 0）。
class CompanionFsException implements Exception {
  /// 创建异常。
  const CompanionFsException(
    this.message, {
    this.status = 0,
    this.partial,
    this.retryFromStart = false,
  });

  /// 可读描述。
  final String message;

  /// 设备返回的正 errno；0 表示本端错误。
  final int status;

  /// 出错前已收到的 payload（READ 重试可用）。
  final Uint8List? partial;

  /// 是否「设备侧 `.part` 与本地文件前缀不符」这类只能整文件重传的错误。
  ///
  /// 与设备上报的 EIO（errno 5）区分开：EIO 多为链路丢帧，交给界面提示重试
  /// 并从设备 `.part` 续传，不应静默整文件重发。
  final bool retryFromStart;

  @override
  String toString() {
    if (status == 0) return message;
    return '$message（errno=$status ${CompanionFs.errnoName(status)}）';
  }
}

/// FS 通道当前不具备使用条件（无 0xFF10 服务 / 0xFF16 未订上 / 已断连）。
class CompanionFsUnavailableException implements Exception {
  /// 创建异常。
  const CompanionFsUnavailableException(this.message);

  /// 可读描述。
  final String message;

  @override
  String toString() => message;
}
