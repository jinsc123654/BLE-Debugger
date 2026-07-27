import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/ble/adv_payload_builder.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/capsule_toast.dart';
import 'package:sifli_companion/ui/ble_debugger/widgets/rssi_chart.dart';

/// 一组去重后的广播内容（A/B 轮流广播时各记一组）。
class _AdvGroup {
  /// 创建广播组。
  _AdvGroup({
    required this.fingerprint,
    required this.rawHex,
    required this.records,
    required this.index,
  });

  /// 内容指纹（用于去重）。
  final String fingerprint;

  /// 原始 AD 十六进制串。
  final String rawHex;

  /// 解析后的 AD 记录列表。
  final List<AdvRecord> records;

  /// 展示序号（从 1 起）。
  final int index;
}

/// 设备详情：广播数据表格 + RSSI 点线图（无需连接）。
class DeviceDetailPage extends StatefulWidget {
  /// 创建设备详情页。
  const DeviceDetailPage({super.key});

  @override
  State<DeviceDetailPage> createState() => _DeviceDetailPageState();
}

/// [DeviceDetailPage] 的状态：跟踪目标设备 RSSI 与多组广播。
class _DeviceDetailPageState extends State<DeviceDetailPage> {
  /// 进入页时的种子扫描结果（确定目标设备）。
  ScanResult? _seed;

  /// 最近一次收到的同设备扫描结果。
  ScanResult? _latest;

  /// RSSI 秒级采样（最多 [_maxSamples] 点）。
  final List<int> _rssiSamples = [];

  /// 去重后的广播组列表（A/B 轮流广播各一组）。
  final List<_AdvGroup> _advGroups = [];

  /// 已见过的广播指纹集合。
  final Set<String> _advFingerprints = {};

  /// 扫描结果订阅。
  StreamSubscription<List<ScanResult>>? _scanSub;

  /// 每秒采一点 RSSI 的定时器。
  Timer? _rssiTimer;

  /// 最新一次扫描到的 RSSI（供定时器采样）。
  int? _latestRssi;

  /// RSSI 窗口点数（= 秒数）。
  static const int _maxSamples = 30; // 30 点 = 30 秒

  /// 最多保留的去重广播组数。
  static const int _maxAdvGroups = 10;

  @override
  void initState() {
    super.initState();
    final arg = Get.arguments;
    if (arg is! ScanResult) {
      WidgetsBinding.instance.addPostFrameCallback((_) => Get.back());
      return;
    }
    _seed = arg;
    _latest = arg;
    _latestRssi = arg.rssi;
    _rssiSamples.add(arg.rssi); // t=0s 起点
    _tryAddAdvGroup(arg.advertisementData);
    _trackRssi();
  }

  /// 新内容才加入列表；重复指纹不刷新。
  bool _tryAddAdvGroup(AdvertisementData adv) {
    final fp = AdvPayloadBuilder.fingerprintOf(adv);
    if (_advFingerprints.contains(fp)) return false;
    if (_advGroups.length >= _maxAdvGroups) return false;
    final records = AdvPayloadBuilder.recordsOf(adv);
    _advFingerprints.add(fp);
    _advGroups.add(
      _AdvGroup(
        fingerprint: fp,
        rawHex: AdvPayloadBuilder.rawHexOf(records),
        records: records,
        index: _advGroups.length + 1,
      ),
    );
    return true;
  }

  /// 将当前 [_latestRssi] 追加到采样窗口。
  void _appendRssiSecond() {
    final rssi = _latestRssi;
    if (rssi == null || !mounted) return;
    setState(() {
      _rssiSamples.add(rssi);
      if (_rssiSamples.length > _maxSamples) {
        _rssiSamples.removeAt(0);
      }
    });
  }

  /// 定向扫描目标设备：更新 RSSI，并收集新广播组。
  Future<void> _trackRssi() async {
    final seed = _seed;
    if (seed == null) return;
    final targetId = seed.device.remoteId.str;
    await BleManager().requestPermissions();
    await BleManager().stopScan();
    _scanSub = BleManager().scanResults.listen((results) {
      for (final r in results) {
        if (r.device.remoteId.str != targetId) continue;
        if (!mounted) return;
        _tryAddAdvGroup(r.advertisementData);
        setState(() {
          _latest = r;
          _latestRssi = r.rssi;
        });
      }
    });
    // 每秒采 1 点，窗口 30 秒
    _rssiTimer?.cancel();
    _rssiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _appendRssiSecond();
    });
    try {
      // continuousUpdates：同一设备多组广播才能轮流收到
      await BleManager().startScan(
        withKeywords: const [],
        timeout: const Duration(seconds: 120),
        continuousUpdates: true,
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _rssiTimer?.cancel();
    _scanSub?.cancel();
    BleManager().stopScan();
    CapsuleToast.dismiss();
    super.dispose();
  }

  /// 复制原始十六进制到剪贴板并提示。
  Future<void> _copyRaw(String raw) async {
    await Clipboard.setData(ClipboardData(text: raw));
    if (!mounted) return;
    CapsuleToast.show(context, LocaleKeys.dbgCopied.tr);
  }

  @override
  Widget build(BuildContext context) {
    final r = _latest ?? _seed;
    if (r == null) {
      return Scaffold(
        backgroundColor: DebuggerTheme.scaffoldBg,
        appBar: AppBar(title: Text(LocaleKeys.dbgAdvData.tr)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final adv = r.advertisementData;
    final name = adv.advName.isNotEmpty
        ? adv.advName
        : (r.device.platformName.isNotEmpty
            ? r.device.platformName
            : LocaleKeys.bleScanUnknownDevice.tr);
    final mac = r.device.remoteId.str;

    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${LocaleKeys.dbgAdvData.tr}($name)',
              style: const TextStyle(fontSize: 17),
            ),
            Text(
              mac,
              style: const TextStyle(
                fontSize: 12,
                color: Colors.white70,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        children: [
          _ChartCard(samples: List.of(_rssiSamples)),
          const SizedBox(height: 12),
          Text(
            LocaleKeys.dbgAdvGroupsCount.trParams({
              'n': '${_advGroups.length}',
              'max': '$_maxAdvGroups',
            }),
            style: const TextStyle(
              fontSize: 13,
              color: DebuggerTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          for (final g in _advGroups) ...[
            _AdvGroupCard(
              title: LocaleKeys.dbgAdvGroup.trParams({'n': '${g.index}'}),
              rawHex: g.rawHex,
              records: g.records,
              onCopy: () => _copyRaw(g.rawHex),
            ),
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}

/// RSSI 图表卡片（含图例）。
class _ChartCard extends StatelessWidget {
  /// 创建图表卡片。
  const _ChartCard({required this.samples});

  /// RSSI 采样点。
  final List<int> samples;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: DebuggerTheme.cardBg,
      elevation: 1.5,
      shadowColor: const Color(0x22000000),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 200,
              child: RssiChart(samples: samples, maxPoints: 30),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: DebuggerTheme.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  LocaleKeys.dbgRssiChart.tr,
                  style: const TextStyle(
                    fontSize: 12,
                    color: DebuggerTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 单组广播详情卡片：原始数据 + AD 表格。
class _AdvGroupCard extends StatelessWidget {
  /// 创建广播组卡片。
  const _AdvGroupCard({
    required this.title,
    required this.rawHex,
    required this.records,
    required this.onCopy,
  });

  /// 组标题（如「广播组 1」）。
  final String title;

  /// 原始十六进制。
  final String rawHex;

  /// AD 记录行。
  final List<AdvRecord> records;

  /// 复制原始数据回调。
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: DebuggerTheme.cardBg,
      elevation: 1.5,
      shadowColor: const Color(0x22000000),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: DebuggerTheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  '${LocaleKeys.dbgRawData.tr}:',
                  style: const TextStyle(
                    fontSize: 14,
                    color: DebuggerTheme.textPrimary,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: onCopy,
                  style: TextButton.styleFrom(
                    foregroundColor: DebuggerTheme.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(LocaleKeys.dbgCopy.tr),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: DebuggerTheme.cardBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF90CAF9)),
              ),
              child: SelectableText(
                rawHex,
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  fontFamily: 'monospace',
                  color: DebuggerTheme.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '${LocaleKeys.dbgAdvDetail.tr}:',
              style: const TextStyle(
                fontSize: 14,
                color: DebuggerTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            _AdvTable(records: records),
          ],
        ),
      ),
    );
  }
}

/// 广播 AD 结构表格（长度 / 类型 / 值）。
class _AdvTable extends StatelessWidget {
  /// 创建 AD 表格。
  const _AdvTable({required this.records});

  /// 表格行数据。
  final List<AdvRecord> records;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: DebuggerTheme.cardBg,
      elevation: 0,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Table(
        border: TableBorder.all(color: DebuggerTheme.divider, width: 1),
        columnWidths: const {
          0: FlexColumnWidth(1.1),
          1: FlexColumnWidth(1.4),
          2: FlexColumnWidth(4.2),
        },
        children: [
          TableRow(
            decoration: const BoxDecoration(color: Color(0xFFF5F7FA)),
            children: [
              _header(LocaleKeys.dbgAdvLen.tr),
              _header(LocaleKeys.dbgAdvType.tr),
              _header(LocaleKeys.dbgAdvValue.tr),
            ],
          ),
          if (records.isEmpty)
            TableRow(
              children: [
                _cell('-'),
                _cell('-'),
                _cell(LocaleKeys.dbgAdvEmpty.tr),
              ],
            )
          else
            for (final r in records)
              TableRow(
                children: [
                  _cell('${r.length}'),
                  _cell(r.typeHex),
                  _cell(r.valueHex, align: TextAlign.left),
                ],
              ),
        ],
      ),
    );
  }

  /// 表头单元格。
  Widget _header(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: DebuggerTheme.textPrimary,
        ),
      ),
    );
  }

  /// 数据单元格。
  Widget _cell(String text, {TextAlign align = TextAlign.center}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: SelectableText(
        text,
        textAlign: align,
        style: const TextStyle(
          fontSize: 12,
          height: 1.3,
          fontFamily: 'monospace',
          color: DebuggerTheme.textPrimary,
        ),
      ),
    );
  }
}
