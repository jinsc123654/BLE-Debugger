import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/ble/ble_payload_codec.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 日志行类型。
enum BleLogKind {
  /// 系统提示。
  sys,

  /// 发送。
  tx,

  /// 接收。
  rx,
}

/// 写入应答模式。
enum BleWriteMode {
  /// 带响应。
  withResponse,

  /// 无响应。
  withoutResponse,

  /// Signed write（若设备支持）。
  signed,
}

/// 单条发送历史（可再次发送）。
class BleSendHistoryEntry {
  /// 创建发送历史。
  BleSendHistoryEntry({
    required this.text,
    required this.sendFormat,
    required this.writeMode,
    required this.at,
    this.fromLoop = false,
  });

  /// 发送内容（输入框原文）。
  final String text;

  /// 当时的发送编码。
  final BlePayloadFormat sendFormat;

  /// 当时的写入模式。
  final BleWriteMode writeMode;

  /// 记录时间（手动发送时刻 / 开启循环时刻）。
  final DateTime at;

  /// 是否来自「开启循环发送」（循环过程中只记这一条）。
  final bool fromLoop;

  /// 序列化为 JSON。
  Map<String, dynamic> toJson() => {
        'text': text,
        'format': switch (sendFormat) {
          BlePayloadFormat.hex => 'hex',
          BlePayloadFormat.ascii => 'ascii',
          BlePayloadFormat.utf8 => 'utf8',
          BlePayloadFormat.gbk => 'gbk',
        },
        'mode': switch (writeMode) {
          BleWriteMode.withResponse => 'default',
          BleWriteMode.withoutResponse => 'no_rsp',
          BleWriteMode.signed => 'signed',
        },
        'at': at.millisecondsSinceEpoch,
        'loop': fromLoop,
      };

  /// 从 JSON 解析；失败返回 null。
  static BleSendHistoryEntry? fromJson(Map<String, dynamic> json) {
    final text = json['text'] as String?;
    if (text == null || text.isEmpty) return null;
    final format = switch (json['format'] as String?) {
      'hex' => BlePayloadFormat.hex,
      'ascii' => BlePayloadFormat.ascii,
      'utf8' => BlePayloadFormat.utf8,
      'gbk' => BlePayloadFormat.gbk,
      _ => BlePayloadFormat.hex,
    };
    final mode = switch (json['mode'] as String?) {
      'no_rsp' => BleWriteMode.withoutResponse,
      'signed' => BleWriteMode.signed,
      _ => BleWriteMode.withResponse,
    };
    final atMs = json['at'];
    final at = atMs is int
        ? DateTime.fromMillisecondsSinceEpoch(atMs)
        : DateTime.now();
    return BleSendHistoryEntry(
      text: text,
      sendFormat: format,
      writeMode: mode,
      at: at,
      fromLoop: json['loop'] == true,
    );
  }
}

/// 单条收发/系统日志。
class BleLogEntry {
  /// 创建日志条目。
  BleLogEntry({
    required this.ts,
    required this.kind,
    required this.text,
    this.bytes = 0,
    this.payload,
  });

  /// 时间戳文本。
  final String ts;

  /// 类型。
  final BleLogKind kind;

  /// 已按显示格式解码的文本。
  final String text;

  /// 字节数。
  final int bytes;

  /// 原始载荷（TX/RX）；系统日志为 null。
  final List<int>? payload;
}

/// 单台已连接外设的后台会话：日志、统计、发送参数在页面退出后仍保留。
class BleDeviceSession extends ChangeNotifier {
  /// 创建设备会话。
  BleDeviceSession(this.deviceId) {
    _rateEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // 每秒滚动桶并刷新 UI，避免只显示 0 且无定时推进。
    _rateTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _rollRateBuckets();
      if (!paused) {
        _scheduleUiNotify();
      }
    });
  }

  /// 设备 remoteId。
  final String deviceId;

  /// 缓存的 GATT 服务（再次进入可跳过 discover）。
  List<BluetoothService>? services;

  /// 最近协商到的 MTU。
  int mtu = 23;

  /// 显示解码格式。
  BlePayloadFormat displayFormat = BlePayloadFormat.ascii;

  /// 发送编码格式。
  BlePayloadFormat sendFormat = BlePayloadFormat.hex;

  /// 换行符。
  BleLineEnding lineEnding = BleLineEnding.none;

  /// 写入模式。
  BleWriteMode writeMode = BleWriteMode.withResponse;

  /// 当前写入特征 UUID（小写）。
  String? writeCharUuid;

  /// 发送输入框内容（后台循环发送仍用此文本）。
  String inputText = '';

  /// 循环发送间隔 ms。
  int loopDelayMs = 10;

  /// 是否循环发送（由 [BleManager] 持有 Timer）。
  bool loopSend = false;

  /// 日志区是否显示发送行。
  bool showSend = true;

  /// 自动滚到顶（新日志从上方出现）。
  bool autoScroll = true;

  /// 简化显示（UI 用）。
  bool simplify = false;

  /// 暂停时只停止 UI 刷新，仍继续写入日志；恢复后一次性展示。
  bool paused = false;

  /// 发送面板是否展开（仅 UI；页面内悬浮按钮控制，默认收起）。
  bool sendPanelExpanded = false;

  /// 发送 FAB 相对内容区左上角的位置；`null` 表示默认右下角。
  Offset? sendFabOffset;

  /// 蓝牙服务页已展开的服务 UUID（完整 128 位小写）；页面退出后仍保留。
  final Set<String> expandedServiceUuids = {};

  /// 特征 id → 最近一次读取展示文本（服务页属性下方）。
  final Map<String, String> lastReadValues = {};

  /// 内存中的收发/系统日志（新在前；超出 [maxLogs] 时从尾部裁剪旧条）。
  final List<BleLogEntry> _logs = [];

  /// 单会话最多保留的日志条数。
  static const int maxLogs = 1000;

  /// 发送历史（新在前，持久化到磁盘）。
  final List<BleSendHistoryEntry> _sendHistory = [];

  /// 每设备最多保留的发送历史条数。
  static const int maxSendHistory = 100;

  /// 是否已完成从磁盘加载发送历史。
  bool _historyLoaded = false;

  /// 进行中的历史加载 Future（保证幂等只加载一次）。
  Future<void>? _historyLoadFuture;

  /// 发送历史（新在前）。
  List<BleSendHistoryEntry> get sendHistory =>
      List<BleSendHistoryEntry>.unmodifiable(_sendHistory);

  /// 从磁盘加载本设备发送历史（幂等）。
  Future<void> ensureSendHistoryLoaded() {
    return _historyLoadFuture ??= _loadSendHistoryFromDisk();
  }

  /// 从 KV 反序列化发送历史到 [_sendHistory]；损坏数据则忽略。
  Future<void> _loadSendHistoryFromDisk() async {
    if (_historyLoaded) return;
    try {
      final raw = await CacheData().getString(
        '${AppKeys.bleSendHistoryPrefix}$deviceId',
      );
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw) as List<dynamic>;
        final parsed = <BleSendHistoryEntry>[];
        for (final item in list) {
          if (item is! Map) continue;
          final e = BleSendHistoryEntry.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (e != null) parsed.add(e);
        }
        _sendHistory
          ..clear()
          ..addAll(parsed.take(maxSendHistory));
      }
    } catch (_) {
      // 忽略损坏数据。
    }
    _historyLoaded = true;
    _notifyNow();
  }

  /// 将当前发送历史序列化写入磁盘。
  Future<void> _persistSendHistory() async {
    await ensureSendHistoryLoaded();
    final payload = jsonEncode(
      _sendHistory.map((e) => e.toJson()).toList(growable: false),
    );
    await CacheData().setString(
      '${AppKeys.bleSendHistoryPrefix}$deviceId',
      payload,
    );
  }

  /// 追加一条发送历史；内容相同则只更新时间并置顶；并持久化（每设备最多 100 条）。
  void addSendHistory({
    required String text,
    required bool fromLoop,
  }) {
    if (text.isEmpty) return;
    unawaited(_addSendHistoryAsync(text: text, fromLoop: fromLoop));
  }

  /// 异步追加/置顶历史并持久化；同内容同编码同写入模式则只更新时间。
  Future<void> _addSendHistoryAsync({
    required String text,
    required bool fromLoop,
  }) async {
    await ensureSendHistoryLoaded();
    final now = DateTime.now();
    final sameIdx = _sendHistory.indexWhere(
      (e) =>
          e.text == text &&
          e.sendFormat == sendFormat &&
          e.writeMode == writeMode,
    );
    if (sameIdx >= 0) {
      final old = _sendHistory.removeAt(sameIdx);
      _sendHistory.insert(
        0,
        BleSendHistoryEntry(
          text: old.text,
          sendFormat: old.sendFormat,
          writeMode: old.writeMode,
          at: now,
          fromLoop: fromLoop,
        ),
      );
    } else {
      _sendHistory.insert(
        0,
        BleSendHistoryEntry(
          text: text,
          sendFormat: sendFormat,
          writeMode: writeMode,
          at: now,
          fromLoop: fromLoop,
        ),
      );
    }
    if (_sendHistory.length > maxSendHistory) {
      _sendHistory.removeRange(maxSendHistory, _sendHistory.length);
    }
    _notifyNow();
    await _persistSendHistory();
  }

  /// 清空发送历史（含磁盘）。
  void clearSendHistory() {
    unawaited(_clearSendHistoryAsync());
  }

  /// 异步清空内存与磁盘中的发送历史。
  Future<void> _clearSendHistoryAsync() async {
    await ensureSendHistoryLoaded();
    _sendHistory.clear();
    _notifyNow();
    await CacheData().remove('${AppKeys.bleSendHistoryPrefix}$deviceId');
  }

  /// 累计接收包数。
  int rxPackets = 0;

  /// 累计接收字节数。
  int rxBytes = 0;

  /// 累计发送成功包数。
  int txOkPackets = 0;

  /// 累计发送成功字节数。
  int txOkBytes = 0;

  /// 累计发送失败包数。
  int txFailPackets = 0;

  /// 累计发送失败字节数。
  int txFailBytes = 0;

  /// 最近 5 秒 RX 包/秒（可增长列表；[0] 最旧，[4] 当前秒）。
  final List<int> _rxPerSecond = List<int>.generate(5, (_) => 0);

  /// 最近 5 秒 TX 包/秒。
  final List<int> _txPerSecond = List<int>.generate(5, (_) => 0);

  /// 当前桶对应的 Unix 秒。
  int _rateEpochSec = 0;

  /// 每秒滚动速率桶的定时器。
  Timer? _rateTimer;

  /// 合并高频 UI 刷新的防抖定时器。
  Timer? _uiNotifyTimer;

  /// 循环发送时 TX 日志采样时间，避免每包写日志拖慢主线程。
  DateTime? _lastTxLogAt;

  /// 只读：近 5 秒 RX 包/秒。
  List<int> get rxPerSecondHistory {
    _rollRateBuckets();
    return List<int>.unmodifiable(_rxPerSecond);
  }

  /// 只读：近 5 秒 TX 包/秒。
  List<int> get txPerSecondHistory {
    _rollRateBuckets();
    return List<int>.unmodifiable(_txPerSecond);
  }

  /// 当前这一秒 RX（= history 最后一格）。
  int get rxThisSecond {
    _rollRateBuckets();
    return _rxPerSecond.last;
  }

  /// 当前这一秒 TX。
  int get txThisSecond {
    _rollRateBuckets();
    return _txPerSecond.last;
  }

  /// 只读日志列表。
  List<BleLogEntry> get logs => List.unmodifiable(_logs);

  /// 高频收发时合并 UI 通知（约 20Hz），避免每包都触发重建卡死交互。
  /// 暂停时不刷新界面，数据仍写入 [_logs]。
  void _scheduleUiNotify() {
    if (paused) return;
    if (_uiNotifyTimer?.isActive ?? false) return;
    _uiNotifyTimer = Timer(const Duration(milliseconds: 50), notifyListeners);
  }

  /// 立即通知监听者（取消待处理的合并刷新）。
  void _notifyNow() {
    _uiNotifyTimer?.cancel();
    notifyListeners();
  }

  /// 切换暂停：暂停只冻 UI；恢复后立刻刷出暂停期间的全部日志。
  void setPaused(bool value) {
    if (paused == value) return;
    paused = value;
    _notifyNow();
  }

  /// 当前时刻的 `HH:mm:ss.SSS` 文本，用于日志行时间戳。
  static String _nowTs() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.'
        '${now.millisecond.toString().padLeft(3, '0')}';
  }

  /// 按墙钟秒推进速率桶；跨越多秒时左移并补零。
  void _rollRateBuckets() {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (_rateEpochSec == 0) {
      _rateEpochSec = nowSec;
      return;
    }
    final gap = nowSec - _rateEpochSec;
    if (gap <= 0) return;
    if (gap >= _rxPerSecond.length) {
      for (var i = 0; i < _rxPerSecond.length; i++) {
        _rxPerSecond[i] = 0;
        _txPerSecond[i] = 0;
      }
    } else {
      for (var i = 0; i < gap; i++) {
        _rxPerSecond.removeAt(0);
        _rxPerSecond.add(0);
        _txPerSecond.removeAt(0);
        _txPerSecond.add(0);
      }
    }
    _rateEpochSec = nowSec;
  }

  /// 当前秒 RX 包计数 +1。
  void _noteRxPacket() {
    _rollRateBuckets();
    _rxPerSecond[_rxPerSecond.length - 1]++;
  }

  /// 当前秒 TX 包计数 +1。
  void _noteTxPacket() {
    _rollRateBuckets();
    _txPerSecond[_txPerSecond.length - 1]++;
  }

  /// 追加系统日志。
  void appendSys(String msg) {
    _logs.insert(0, BleLogEntry(ts: _nowTs(), kind: BleLogKind.sys, text: msg));
    _trim();
    if (paused) return;
    _notifyNow();
  }

  /// 追加 RX（后台 notify / 读特征）。暂停时仍写入日志，仅不刷新 UI。
  void appendRx(List<int> bytes) {
    _noteRxPacket();
    final text = BlePayloadCodec.decode(bytes, displayFormat);
    rxPackets++;
    rxBytes += bytes.length;
    _logs.insert(
      0,
      BleLogEntry(
        ts: _nowTs(),
        kind: BleLogKind.rx,
        text: text,
        bytes: bytes.length,
        payload: List<int>.from(bytes),
      ),
    );
    _trim();
    _scheduleUiNotify();
  }

  /// 追加 TX 成功日志。暂停时仍写入，仅不刷新 UI。
  ///
  /// 循环发送时最多约每 50ms 记一行，计数仍由 [recordTxOk] 全量更新。
  void appendTx(List<int> bytes) {
    if (!showSend) {
      _scheduleUiNotify();
      return;
    }
    if (loopSend) {
      final now = DateTime.now();
      if (_lastTxLogAt != null &&
          now.difference(_lastTxLogAt!) < const Duration(milliseconds: 50)) {
        return;
      }
      _lastTxLogAt = now;
    }
    final text = BlePayloadCodec.decode(bytes, displayFormat);
    _logs.insert(
      0,
      BleLogEntry(
        ts: _nowTs(),
        kind: BleLogKind.tx,
        text: text,
        bytes: bytes.length,
        payload: List<int>.from(bytes),
      ),
    );
    _trim();
    _scheduleUiNotify();
  }

  /// 记录一次发送成功。
  void recordTxOk(int byteCount) {
    _noteTxPacket();
    txOkPackets++;
    txOkBytes += byteCount;
    _scheduleUiNotify();
  }

  /// 记录一次发送失败。
  void recordTxFail(int byteCount) {
    txFailPackets++;
    txFailBytes += byteCount;
    _scheduleUiNotify();
  }

  /// 清空日志与计数。
  void clearLogs() {
    _logs.clear();
    rxPackets = rxBytes = 0;
    txOkPackets = txOkBytes = 0;
    txFailPackets = txFailBytes = 0;
    for (var i = 0; i < _rxPerSecond.length; i++) {
      _rxPerSecond[i] = 0;
      _txPerSecond[i] = 0;
    }
    _rateEpochSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _notifyNow();
  }

  /// 超出 [maxLogs] 时丢弃最旧日志（列表尾部）。
  void _trim() {
    if (_logs.length > maxLogs) {
      _logs.removeRange(maxLogs, _logs.length);
    }
  }

  /// 在缓存服务中查找写入特征。
  BluetoothCharacteristic? findWriteCharacteristic() {
    final uuid = writeCharUuid?.toLowerCase();
    if (uuid == null || services == null) return null;
    for (final s in services!) {
      for (final c in s.characteristics) {
        final cu = c.uuid.str.toLowerCase();
        if (cu == uuid || uuid.endsWith(cu) || cu.endsWith(uuid)) {
          if (c.properties.write || c.properties.writeWithoutResponse) {
            return c;
          }
        }
      }
    }
    return null;
  }

  /// UI 状态变更后刷新监听者。
  void touch() => _notifyNow();

  /// 取消速率与 UI 定时器并释放监听者。
  @override
  void dispose() {
    _uiNotifyTimer?.cancel();
    _rateTimer?.cancel();
    super.dispose();
  }
}
