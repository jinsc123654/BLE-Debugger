import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:get/get.dart';
import 'package:sifli_companion/app/app_keys.dart';
import 'package:sifli_companion/app/app_routes.dart';
import 'package:sifli_companion/ble/ble_device_history.dart';
import 'package:sifli_companion/ble/ble_manager.dart';
import 'package:sifli_companion/i18n/locale_keys.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';
import 'package:sifli_companion/utils/cache_data.dart';

/// 设备页：可用设备 / 活动连接（蓝白列表风格）。
class CentralScanPage extends StatefulWidget {
  /// 创建设备页。
  const CentralScanPage({super.key});

  @override
  State<CentralScanPage> createState() => _CentralScanPageState();
}

/// [CentralScanPage] 的状态：扫描列表、循环扫描与活动连接。
class _CentralScanPageState extends State<CentralScanPage>
    with SingleTickerProviderStateMixin {
  /// 当前扫描到的设备（remoteId → 最新 [ScanResult]）。
  final Map<String, ScanResult> _devices = {};

  /// 历史设备 id → 上次连接时间（优先排序 + 图标标记）。
  final Map<String, int> _historyLastMs = {};

  /// 扫描结果流订阅。
  StreamSubscription<List<ScanResult>>? _scanSub;

  /// 系统 isScanning 状态订阅（驱动循环扫描）。
  StreamSubscription<bool>? _isScanningSub;

  /// 「可用 / 活动」双页签控制器。
  late final TabController _tabCtrl;

  /// 是否正在扫描。
  bool _scanning = false;

  /// 扫描/权限错误提示。
  String? _error;

  /// 循环扫描间隔定时器（停扫后短暂延迟再开扫）。
  Timer? _loopTimer;

  /// 扫描 UI 刷新节流定时器（约 350ms）。
  Timer? _scanUiThrottle;

  /// 节流窗口内是否有待刷新的扫描变更。
  bool _scanUiPending = false;

  /// 排序结果缓存；设备变化或连接变化时置空。
  List<ScanResult>? _sortedCache;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
    BleManager().connectionListenable.addListener(_onConnectionChanged);
    BleManager().loopScanListenable.addListener(_onLoopScanChanged);
    _isScanningSub = FlutterBluePlus.isScanning.listen((v) {
      if (mounted) setState(() => _scanning = v);
      if (!v &&
          BleManager().loopScanEnabled &&
          mounted &&
          _tabCtrl.index == 0 &&
          !BleManager().isCentralPaused) {
        _loopTimer?.cancel();
        _loopTimer = Timer(const Duration(milliseconds: 600), () {
          if (mounted &&
              BleManager().loopScanEnabled &&
              !_scanning &&
              !BleManager().isCentralPaused) {
            _startScan(clear: false);
          }
        });
      }
    });
    _bootstrap();
  }

  /// 连接列表变化时清空排序缓存并刷新。
  void _onConnectionChanged() {
    if (mounted) {
      _sortedCache = null;
      setState(() {});
    }
  }

  /// 设置页切换循环搜索后即时生效。
  void _onLoopScanChanged() {
    if (!mounted) return;
    final enabled = BleManager().loopScanEnabled;
    if (!enabled) {
      _loopTimer?.cancel();
      return;
    }
    if (!_scanning &&
        !BleManager().isCentralPaused &&
        _tabCtrl.index == 0) {
      _startScan(clear: false);
    }
  }

  /// 加载历史 id 后启动首次扫描。
  Future<void> _bootstrap() async {
    // init() 可能尚未写完；再读一次同步到 BleManager
    final loop = await CacheData().getBool(AppKeys.bleLoopScanKey) ?? false;
    if (loop != BleManager().loopScanEnabled) {
      BleManager().loopScanListenable.value = loop;
    }
    await _loadHistoryIds();
    await _startScan();
  }

  /// 刷新历史设备 id → 上次连接时间映射。
  Future<void> _loadHistoryIds() async {
    final map = await BleDeviceHistory().lastConnectedMap();
    if (!mounted) return;
    setState(() {
      _historyLastMs
        ..clear()
        ..addAll(map);
      _sortedCache = null;
    });
  }

  @override
  void dispose() {
    BleManager().connectionListenable.removeListener(_onConnectionChanged);
    BleManager().loopScanListenable.removeListener(_onLoopScanChanged);
    _loopTimer?.cancel();
    _scanUiThrottle?.cancel();
    _scanSub?.cancel();
    _isScanningSub?.cancel();
    _tabCtrl.dispose();
    BleManager().stopScan();
    super.dispose();
  }

  /// 节流刷新扫描列表：合并高频 RSSI 更新，避免每包 setState。
  void _scheduleScanUi() {
    _scanUiPending = true;
    if (_scanUiThrottle?.isActive ?? false) return;
    _scanUiThrottle = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || !_scanUiPending) return;
      _scanUiPending = false;
      _sortedCache = null;
      setState(() {});
    });
  }

  /// 申请权限并开始扫描；[clear] 为 true 时清空已有结果。
  Future<void> _startScan({bool clear = true}) async {
    if (BleManager().isCentralPaused) return;
    setState(() {
      _error = null;
      if (clear) {
        _devices.clear();
        _sortedCache = null;
      }
    });
    final ok = await BleManager().requestPermissions();
    if (!ok) {
      setState(() => _error = LocaleKeys.bleScanPermissionDenied.tr);
      return;
    }
    if (BleManager().isCentralPaused) return;
    if (BleManager().adapterState != BluetoothAdapterState.on) {
      await BleManager().turnOn();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (BleManager().adapterState != BluetoothAdapterState.on) {
        setState(() => _error = LocaleKeys.bleScanTurnOnBluetooth.tr);
        return;
      }
    }

    await _scanSub?.cancel();
    _scanSub = BleManager().scanResults.listen((results) {
      if (!mounted) return;
      var meaningful = false;
      for (final r in results) {
        final id = r.device.remoteId.str;
        final old = _devices[id];
        _devices[id] = r;
        if (old == null) {
          meaningful = true;
        } else if ((old.rssi - r.rssi).abs() >= 4) {
          meaningful = true;
        } else {
          final on = old.advertisementData.advName;
          final nn = r.advertisementData.advName;
          if (on != nn) meaningful = true;
        }
      }
      if (meaningful) _scheduleScanUi();
    });

    try {
      if (BleManager().isCentralPaused) return;
      await BleManager().startScan(withKeywords: const []);
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              _error = LocaleKeys.bleScanStartFailed.trParams({'error': '$e'}),
        );
      }
    }
  }

  /// 下拉刷新：重载历史并清空后重扫。
  Future<void> _onPullRefresh() async {
    await _loadHistoryIds();
    await _startScan(clear: true);
    // 给扫描一点时间出结果，避免指示器立刻收回
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }

  /// 停止扫描并取消循环定时器。
  Future<void> _stopScan() async {
    _loopTimer?.cancel();
    await BleManager().stopScan();
  }

  /// 解析展示用设备名（广播名 → 平台名 → 未知）。
  String _name(ScanResult r) {
    final n = r.advertisementData.advName;
    if (n.isNotEmpty) return n;
    if (r.device.platformName.isNotEmpty) return r.device.platformName;
    return LocaleKeys.bleScanUnknownDevice.tr;
  }

  /// 历史设备优先，同组内再按 RSSI 降序。
  List<ScanResult> _sortedScanList() {
    final cached = _sortedCache;
    if (cached != null) return cached;
    final list = _devices.values.toList();
    list.sort((a, b) {
      final aHist = _historyLastMs[a.device.remoteId.str];
      final bHist = _historyLastMs[b.device.remoteId.str];
      final aKnown = aHist != null;
      final bKnown = bHist != null;
      if (aKnown != bKnown) return aKnown ? -1 : 1;
      if (aKnown && bKnown) {
        final byTime = bHist.compareTo(aHist);
        if (byTime != 0) return byTime;
      }
      return b.rssi.compareTo(a.rssi);
    });
    _sortedCache = list;
    return list;
  }

  /// 连接设备并进入连接页；失败则恢复扫描。
  Future<void> _connect(ScanResult r) async {
    if (r.device.isConnected || BleManager().isConnectedTo(r.device)) {
      try {
        await BleManager().connect(r.device);
      } catch (_) {}
      await Get.toNamed(
        AppRoutes.bleDebuggerServices,
        arguments: r.device,
      );
      if (mounted) {
        await _loadHistoryIds();
        setState(() {});
        if (BleManager().hasConnections) {
          _tabCtrl.animateTo(1);
        }
      }
      return;
    }

    await _stopScan();
    Get.dialog(
      const Center(child: CircularProgressIndicator()),
      barrierDismissible: false,
    );
    try {
      await BleManager().connect(r.device);
      if (Get.isDialogOpen ?? false) Get.back();
      await Get.toNamed(
        AppRoutes.bleDebuggerServices,
        arguments: r.device,
      );
      if (mounted) {
        await _loadHistoryIds();
        setState(() {});
        if (BleManager().hasConnections) {
          _tabCtrl.animateTo(1);
        }
        if (!_scanning) await _startScan(clear: false);
      }
    } catch (e) {
      if (Get.isDialogOpen ?? false) Get.back();
      Get.snackbar(
        LocaleKeys.bleSnackbarTitle.tr,
        LocaleKeys.bleScanConnectFailed.trParams({'error': '$e'}),
      );
      if (mounted && !_scanning) await _startScan(clear: false);
    }
  }

  /// 断开指定已连接设备。
  Future<void> _disconnectDevice(BluetoothDevice device) async {
    await BleManager().disconnect(device);
    if (mounted) setState(() {});
  }

  /// 打开已连接设备页（默认切到日志页签）。
  Future<void> _openConnected(BluetoothDevice device) async {
    await Get.toNamed(
      AppRoutes.bleDebuggerServices,
      arguments: {
        'device': device,
        'tab': 1,
      },
    );
    if (mounted) {
      setState(() {});
      if (BleManager().hasConnections) {
        _tabCtrl.animateTo(1);
      }
    }
  }

  /// 打开广播详情页；返回后若未在扫则恢复扫描。
  Future<void> _openDetail(ScanResult r) async {
    await Get.toNamed(AppRoutes.bleDebuggerDetail, arguments: r);
    if (!_scanning) await _startScan(clear: false);
  }

  @override
  Widget build(BuildContext context) {
    final list = _sortedScanList();
    final connectedList = BleManager().connectedDevices;

    return Scaffold(
      backgroundColor: DebuggerTheme.scaffoldBg,
      appBar: AppBar(
        titleSpacing: 12,
        title: Row(
          children: [
            Text(LocaleKeys.dbgCentralTitle.tr),
            if (_scanning) ...[
              const SizedBox(width: 10),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: LocaleKeys.refresh.tr,
            onPressed: () => _startScan(),
            icon: const Icon(Icons.auto_fix_high),
          ),
          IconButton(
            tooltip: LocaleKeys.bleScanRescan.tr,
            onPressed: _scanning ? _stopScan : () => _startScan(),
            icon: Icon(_scanning ? Icons.stop : Icons.add),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: ColoredBox(
            color: DebuggerTheme.cardBg,
            child: TabBar(
              controller: _tabCtrl,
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
              labelStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
              tabs: [
                Tab(text: LocaleKeys.dbgTabAvailable.tr),
                Tab(
                  text: connectedList.isEmpty
                      ? LocaleKeys.dbgTabActive.tr
                      : '${LocaleKeys.dbgTabActive.tr}(${connectedList.length})',
                ),
              ],
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          if (_error != null)
            Material(
              color: const Color(0xFFFFEBEE),
              child: ListTile(
                dense: true,
                title: Text(_error!, style: const TextStyle(fontSize: 13)),
                trailing: IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => _error = null),
                ),
              ),
            ),
          Expanded(
            child: TabBarView(
              controller: _tabCtrl,
              children: [
                _buildAvailableList(list, connectedList),
                _buildActiveList(connectedList),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 「可用设备」列表（下拉刷新 + 连接/详情入口）。
  Widget _buildAvailableList(
    List<ScanResult> list,
    List<BluetoothDevice> connectedList,
  ) {
    final connectedIds = {
      for (final d in connectedList) d.remoteId.str,
    };
    return RefreshIndicator(
      color: DebuggerTheme.primary,
      onRefresh: _onPullRefresh,
      child: list.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: MediaQuery.sizeOf(context).height * 0.45,
                  child: Center(
                    child: Text(
                      _scanning
                          ? LocaleKeys.bleScanEmptyScanning.tr
                          : LocaleKeys.bleScanEmptyIdle.tr,
                      style: const TextStyle(color: DebuggerTheme.textSecondary),
                    ),
                  ),
                ),
              ],
            )
          : ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              itemCount: list.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final r = list[i];
                final id = r.device.remoteId.str;
                final isThisConnected = connectedIds.contains(id);
                final isKnown = _historyLastMs.containsKey(id);
                final connectedDevice = isThisConnected
                    ? connectedList.firstWhere(
                        (d) => d.remoteId == r.device.remoteId,
                        orElse: () => r.device,
                      )
                    : null;
                return RepaintBoundary(
                  child: _DeviceCard(
                    key: ValueKey(id),
                    result: r,
                    name: _name(r),
                    isConnected: isThisConnected,
                    isKnownHistory: isKnown,
                    onTap: () => _openDetail(r),
                    onConnect: isThisConnected
                        ? () => _disconnectDevice(connectedDevice ?? r.device)
                        : (r.advertisementData.connectable
                            ? () => _connect(r)
                            : null),
                  ),
                );
              },
            ),
    );
  }

  /// 「活动连接」列表。
  Widget _buildActiveList(List<BluetoothDevice> connectedList) {
    if (connectedList.isEmpty) {
      return Center(
        child: Text(
          LocaleKeys.dbgActiveEmpty.tr,
          style: const TextStyle(color: DebuggerTheme.textSecondary),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      itemCount: connectedList.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final connected = connectedList[i];
        final name = connected.platformName.isNotEmpty
            ? connected.platformName
            : connected.remoteId.str;
        return Material(
          color: DebuggerTheme.cardBg,
          elevation: 2,
          shadowColor: Colors.black26,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _openConnected(connected),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: Row(
                children: [
                  const _BleLeIcon(knownHistory: true),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(
                            fontSize: 16,
                            color: DebuggerTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          connected.remoteId.str,
                          style: const TextStyle(
                            fontSize: 12,
                            color: DebuggerTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => _disconnectDevice(connected),
                    child: Text(LocaleKeys.dbgDisconnect.tr),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 扫描列表中的单台设备卡片。
class _DeviceCard extends StatelessWidget {
  /// 创建设备卡片。
  const _DeviceCard({
    super.key,
    required this.result,
    required this.name,
    required this.isConnected,
    required this.isKnownHistory,
    required this.onTap,
    required this.onConnect,
  });

  /// 扫描结果。
  final ScanResult result;

  /// 展示名。
  final String name;

  /// 是否已连接。
  final bool isConnected;

  /// 是否为历史已知设备。
  final bool isKnownHistory;

  /// 点击卡片（详情或进入已连接页）。
  final VoidCallback onTap;

  /// 连接/断开按钮回调；不可连接时为 null。
  final VoidCallback? onConnect;

  /// 卡片阴影。
  static const _cardShadow = [
    BoxShadow(
      color: Color(0x1A000000),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final connectable = result.advertisementData.connectable;
    final status = isConnected
        ? LocaleKeys.bleScanConnected.trParams({'name': name})
        : isKnownHistory
            ? LocaleKeys.dbgKnownDevice.tr
            : '${LocaleKeys.dbgUnpaired.tr}  ${connectable ? LocaleKeys.dbgConnectable.tr : LocaleKeys.dbgNotConnectable.tr}';

    return DecoratedBox(
      decoration: BoxDecoration(
        color: DebuggerTheme.cardBg,
        borderRadius: BorderRadius.circular(10),
        boxShadow: _cardShadow,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                _BleLeIcon(knownHistory: isKnownHistory),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          height: 1.2,
                          color: DebuggerTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              result.device.remoteId.str,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: DebuggerTheme.textSecondary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${result.rssi} dBm',
                            style: const TextStyle(
                              fontSize: 12,
                              color: DebuggerTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: isConnected || isKnownHistory
                              ? DebuggerTheme.primary
                              : DebuggerTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onConnect != null) ...[
                  const SizedBox(width: 6),
                  FilledButton(
                    onPressed: onConnect,
                    style: FilledButton.styleFrom(
                      backgroundColor: isConnected
                          ? const Color(0xFFE53935)
                          : DebuggerTheme.primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(4),
                      ),
                      textStyle: const TextStyle(fontSize: 13),
                    ),
                    child: Text(
                      isConnected
                          ? LocaleKeys.dbgDisconnect.tr
                          : LocaleKeys.bleScanConnect.tr,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// BLE LE 方标图标；历史设备右上角带历史角标。
class _BleLeIcon extends StatelessWidget {
  /// 创建 LE 图标。
  const _BleLeIcon({this.knownHistory = false});

  /// 是否显示历史角标。
  final bool knownHistory;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: DebuggerTheme.primary,
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: const Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.bluetooth, color: Colors.white, size: 20),
                Text(
                  'LE',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    height: 1,
                  ),
                ),
              ],
            ),
          ),
          if (knownHistory)
            Positioned(
              right: -4,
              top: -4,
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFA000),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: const Icon(
                  Icons.history,
                  size: 11,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
