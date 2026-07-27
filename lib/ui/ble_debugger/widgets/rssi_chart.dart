import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// RSSI 点线图：1 点/秒，最多 [maxPoints] 秒窗口；从左逐点推出，最新点标注 dBm。
class RssiChart extends StatelessWidget {
  /// 创建 RSSI 点线图。
  const RssiChart({
    super.key,
    required this.samples,
    this.maxPoints = 30,
    this.minRssi,
    this.maxRssi,
  });

  /// RSSI 采样（每秒 1 点，单位 dBm）；长度不超过 [maxPoints]。
  final List<int> samples;

  /// 时间窗口秒数（= 最大点数）。
  final int maxPoints;

  /// Y 轴下限（dBm）；为 null 时按数据自适应。
  final int? minRssi;

  /// Y 轴上限（dBm）；为 null 时按数据自适应。
  final int? maxRssi;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _RssiPainter(
        samples: samples,
        maxPoints: maxPoints.clamp(2, 120),
        minRssi: minRssi,
        maxRssi: maxRssi,
        lineColor: DebuggerTheme.primary,
        gridColor: DebuggerTheme.divider,
        axisColor: DebuggerTheme.textSecondary,
      ),
      child: const SizedBox.expand(),
    );
  }
}

/// 绘制 RSSI 网格、折线、数据点与最新点标注。
class _RssiPainter extends CustomPainter {
  /// 创建 RSSI 绘制器。
  _RssiPainter({
    required this.samples,
    required this.maxPoints,
    required this.minRssi,
    required this.maxRssi,
    required this.lineColor,
    required this.gridColor,
    required this.axisColor,
  });

  /// RSSI 采样序列。
  final List<int> samples;

  /// 时间窗口点数。
  final int maxPoints;

  /// 固定 Y 下限；null 表示自适应。
  final int? minRssi;

  /// 固定 Y 上限；null 表示自适应。
  final int? maxRssi;

  /// 折线与数据点颜色。
  final Color lineColor;

  /// 网格线颜色。
  final Color gridColor;

  /// 坐标轴文字颜色。
  final Color axisColor;

  /// 绘图区左边距（留给 Y 轴刻度）。
  static const _left = 36.0;

  /// 绘图区右边距。
  static const _right = 12.0;

  /// 绘图区上边距。
  static const _top = 18.0;

  /// 绘图区下边距（留给 X 轴刻度）。
  static const _bottom = 28.0;

  @override
  void paint(Canvas canvas, Size size) {
    final chart = Rect.fromLTRB(
      _left,
      _top,
      size.width - _right,
      size.height - _bottom,
    );
    if (chart.width <= 0 || chart.height <= 0) return;

    var yMin = minRssi ?? -100;
    var yMax = maxRssi ?? -20;
    if (samples.isNotEmpty) {
      final dataMin = samples.reduce(math.min);
      final dataMax = samples.reduce(math.max);
      yMin = minRssi ?? (dataMin - 5).clamp(-120, 0);
      yMax = maxRssi ?? (dataMax + 5).clamp(-100, 20);
      if (yMax - yMin < 10) {
        yMin = (yMax - 10).clamp(-120, 0);
      }
    }
    final yRange = (yMax - yMin).clamp(1, 200);

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    const yTicks = 4;
    for (var i = 0; i <= yTicks; i++) {
      final t = i / yTicks;
      final y = chart.top + chart.height * t;
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), gridPaint);
      final rssi = (yMax - yRange * t).round();
      final tp = TextPainter(
        text: TextSpan(
          text: '$rssi',
          style: TextStyle(color: axisColor, fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(chart.left - tp.width - 4, y - tp.height / 2));
    }

    // X：按 30 秒窗口均分刻度（1s … 30s）
    for (var i = 0; i <= 3; i++) {
      final t = i / 3;
      final x = chart.left + chart.width * t;
      canvas.drawLine(Offset(x, chart.top), Offset(x, chart.bottom), gridPaint);
      final sec = (1 + (maxPoints - 1) * t).round();
      final tp = TextPainter(
        text: TextSpan(
          text: '${sec}s',
          style: TextStyle(color: axisColor, fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(
          (x - tp.width / 2).clamp(0, size.width - tp.width),
          chart.bottom + 4,
        ),
      );
    }

    final unit = TextPainter(
      text: TextSpan(
        text: 'dBm/s',
        style: TextStyle(color: axisColor, fontSize: 10),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    unit.paint(
      canvas,
      Offset(chart.right - unit.width, size.height - unit.height),
    );

    if (samples.isEmpty) return;

    // 固定步长：第 i 个点在槽位 i（从左），不满 maxPoints 时右侧留空
    final step = chart.width / (maxPoints - 1);

    Offset pointAt(int i) {
      final x = chart.left + step * i;
      final normalized = ((samples[i] - yMin) / yRange).clamp(0.0, 1.0);
      final y = chart.bottom - chart.height * normalized;
      return Offset(x, y);
    }

    final path = Path();
    for (var i = 0; i < samples.length; i++) {
      final p = pointAt(i);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );

    final dotPaint = Paint()..color = lineColor;
    final ringPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    for (var i = 0; i < samples.length; i++) {
      final p = pointAt(i);
      canvas.drawCircle(p, 4, ringPaint);
      canvas.drawCircle(p, 3, dotPaint);
    }

    // 最新点标注信号强度
    final last = samples.last;
    final lp = pointAt(samples.length - 1);
    final label = TextPainter(
      text: TextSpan(
        text: '$last dBm',
        style: TextStyle(
          color: lineColor,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    var lx = lp.dx - label.width / 2;
    var ly = lp.dy - label.height - 6;
    if (ly < chart.top) ly = lp.dy + 8;
    lx = lx.clamp(chart.left, chart.right - label.width);
    label.paint(canvas, Offset(lx, ly));
  }

  @override
  bool shouldRepaint(covariant _RssiPainter oldDelegate) {
    return oldDelegate.samples != samples ||
        oldDelegate.maxPoints != maxPoints ||
        oldDelegate.lineColor != lineColor;
  }
}
