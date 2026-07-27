import 'package:flutter/material.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// 可拖动的「发送」悬浮按钮。
///
/// 拖动只更新自身 [Positioned]，不触发父级 setState，避免列表被实时推挤；
/// 仅在松手时通过 [onOffsetChanged] 回写位置。
class DraggableSendFab extends StatefulWidget {
  /// 创建可拖动发送 FAB。
  const DraggableSendFab({
    super.key,
    required this.label,
    required this.onPressed,
    this.initialOffset,
    this.onOffsetChanged,
    this.heroTag = 'ble_draggable_send_fab',
  });

  /// 按钮文案。
  final String label;

  /// 点击展开发送面板。
  final VoidCallback onPressed;

  /// 相对父级左上角的位置；`null` 表示默认贴右下角。
  final Offset? initialOffset;

  /// 拖动结束时回调最终位置（相对父级左上角）。
  final ValueChanged<Offset>? onOffsetChanged;

  /// FAB [heroTag]，同树多实例时需区分。
  final Object? heroTag;

  @override
  State<DraggableSendFab> createState() => _DraggableSendFabState();
}

class _DraggableSendFabState extends State<DraggableSendFab> {
  /// 相对父级左上角；`null` 时用默认右下角。
  Offset? _pos;

  /// 父级尺寸（LayoutBuilder）。
  Size _parentSize = Size.zero;

  /// FAB 近似尺寸（用于边界钳制；首帧后用实际测量纠正）。
  Size _fabSize = const Size(118, 56);

  /// 是否正在拖动（拖动中忽略外部 initialOffset 同步）。
  bool _dragging = false;

  final GlobalKey _fabKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _pos = widget.initialOffset;
  }

  @override
  void didUpdateWidget(covariant DraggableSendFab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && widget.initialOffset != oldWidget.initialOffset) {
      _pos = widget.initialOffset;
    }
  }

  Offset _defaultPos() {
    const margin = 16.0;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Offset(
      (_parentSize.width - _fabSize.width - margin).clamp(0.0, double.infinity),
      (_parentSize.height - _fabSize.height - margin - bottomInset)
          .clamp(0.0, double.infinity),
    );
  }

  Offset _clamp(Offset raw) {
    final maxX = (_parentSize.width - _fabSize.width).clamp(0.0, double.infinity);
    final maxY =
        (_parentSize.height - _fabSize.height).clamp(0.0, double.infinity);
    return Offset(raw.dx.clamp(0.0, maxX), raw.dy.clamp(0.0, maxY));
  }

  void _measureFab() {
    final box = _fabKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final size = box.size;
    if ((size.width - _fabSize.width).abs() < 0.5 &&
        (size.height - _fabSize.height).abs() < 0.5) {
      return;
    }
    setState(() {
      _fabSize = size;
      if (_pos != null) _pos = _clamp(_pos!);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _parentSize = Size(constraints.maxWidth, constraints.maxHeight);
        final pos = _clamp(_pos ?? _defaultPos());
        WidgetsBinding.instance.addPostFrameCallback((_) => _measureFab());
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: pos.dx,
              top: pos.dy,
              child: GestureDetector(
                onPanStart: (_) => _dragging = true,
                onPanUpdate: (details) {
                  setState(() {
                    final base = _pos ?? pos;
                    _pos = _clamp(base + details.delta);
                  });
                },
                onPanEnd: (_) {
                  _dragging = false;
                  final saved = _pos ?? pos;
                  widget.onOffsetChanged?.call(saved);
                },
                onPanCancel: () => _dragging = false,
                child: FloatingActionButton.extended(
                  key: _fabKey,
                  heroTag: widget.heroTag,
                  onPressed: widget.onPressed,
                  backgroundColor: DebuggerTheme.primary,
                  foregroundColor: Colors.white,
                  icon: const Icon(Icons.upload),
                  label: Text(widget.label),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
