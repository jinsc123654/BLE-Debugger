import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sifli_companion/ui/ble_debugger/theme/debugger_theme.dart';

/// 轻量胶囊提示：贴系统底部安全区，不拦截点击。
class CapsuleToast {
  /// 禁止实例化（仅静态 API）。
  CapsuleToast._();

  /// 当前 Overlay 条目；同时只展示一条。
  static OverlayEntry? _entry;

  /// 自动消失定时器。
  static Timer? _timer;

  /// 在 [context] 对应 Overlay 上展示胶囊；[error] 为失败时用红色。
  static void show(
    BuildContext context,
    String message, {
    bool error = false,
    Duration duration = const Duration(milliseconds: 900),
  }) {
    dismiss();
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;

    // 必须用调用方 context：键盘弹出时 viewInsets 在此才准确；
    // Overlay 子树里可能读不到输入法高度，胶囊会被挡在键盘后面。
    final mq = MediaQuery.of(context);
    final keyboard = mq.viewInsets.bottom;
    final safeBottom = mq.padding.bottom;
    final bottom = (keyboard > 0 ? keyboard : safeBottom) + 8;

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) {
        return Positioned(
          left: 32,
          right: 32,
          bottom: bottom,
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Material(
                color: Colors.transparent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: (error
                              ? const Color(0xFFC62828)
                              : DebuggerTheme.primary)
                          .withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 8,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Text(
                        message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    _entry = entry;
    overlay.insert(entry);
    _timer = Timer(duration, () {
      if (identical(_entry, entry)) dismiss();
    });
  }

  /// 立即移除当前胶囊。
  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    final entry = _entry;
    _entry = null;
    if (entry == null) return;
    try {
      entry.remove();
    } catch (_) {
      // 路由切换时 Overlay 可能已拆掉，忽略重复 remove
    }
  }
}
