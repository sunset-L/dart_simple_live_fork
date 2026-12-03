import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 回到实际滚动起点；空列表或尚未挂载的页面不做处理，也不触发刷新。
void scrollControllerToTop(ScrollController controller) {
  for (final position in controller.positions.toList()) {
    if (!position.hasContentDimensions ||
        position.pixels == position.minScrollExtent) {
      continue;
    }
    position.animateTo(
      position.minScrollExtent,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }
}

/// 旁听双击，不参与手势竞争，保留 Tab 单击、长按及横向滑动的原有响应。
class DoubleTapToTop extends StatefulWidget {
  final Widget child;
  final VoidCallback onDoubleTap;

  const DoubleTapToTop({
    super.key,
    required this.child,
    required this.onDoubleTap,
  });

  @override
  State<DoubleTapToTop> createState() => _DoubleTapToTopState();
}

class _DoubleTapToTopState extends State<DoubleTapToTop> {
  final Set<int> _pointers = {};
  int? _activePointer;
  double _touchSlop = kTouchSlop;
  Offset? _downPosition;
  Duration? _downTime;
  Offset? _lastTapPosition;
  Duration? _lastTapTime;

  void _resetTaps() {
    _activePointer = null;
    _downPosition = null;
    _downTime = null;
    _lastTapPosition = null;
    _lastTapTime = null;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers.add(event.pointer);
    if (_pointers.length != 1 || event.buttons != kPrimaryButton) {
      _resetTaps();
      return;
    }
    _touchSlop = computeHitSlop(
      event.kind,
      MediaQuery.maybeOf(context)?.gestureSettings,
    );
    _activePointer = event.pointer;
    _downPosition = event.position;
    _downTime = event.timeStamp;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointer == event.pointer &&
        (event.position - _downPosition!).distance > _touchSlop) {
      _resetTaps();
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _pointers.remove(event.pointer);
    if (_activePointer != event.pointer) return;
    final downTime = _downTime!;
    final downPosition = _downPosition!;
    if (event.timeStamp - downTime >= kLongPressTimeout ||
        (event.position - downPosition).distance > _touchSlop) {
      _resetTaps();
      return;
    }
    final lastTapTime = _lastTapTime;
    final lastTapPosition = _lastTapPosition;
    final interval = lastTapTime == null ? null : downTime - lastTapTime;
    final isDoubleTap = interval != null &&
        interval >= kDoubleTapMinTime &&
        interval <= kDoubleTapTimeout &&
        lastTapPosition != null &&
        (downPosition - lastTapPosition).distance <= kDoubleTapSlop;
    _activePointer = null;
    _downPosition = null;
    _downTime = null;
    if (isDoubleTap) {
      _resetTaps();
      widget.onDoubleTap();
    } else {
      _lastTapTime = event.timeStamp;
      _lastTapPosition = downPosition;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: (event) {
        _pointers.remove(event.pointer);
        _resetTaps();
      },
      child: widget.child,
    );
  }
}

/// 为普通设置、工具页的主列表提供独立的滚动控制器。
extension ScrollToTopPage on Widget {
  Widget withScrollToTop() => ScrollToTopScope(child: this);
}

class ScrollToTopScope extends StatefulWidget {
  final Widget child;

  const ScrollToTopScope({super.key, required this.child});

  @override
  State<ScrollToTopScope> createState() => _ScrollToTopScopeState();
}

class _ScrollToTopScopeState extends State<ScrollToTopScope> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PrimaryScrollController(
      controller: _controller,
      automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
      child: widget.child,
    );
  }
}

class ScrollToTopTitle extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;

  const ScrollToTopTitle({super.key, required this.child, this.onTap});

  @override
  Widget build(BuildContext context) {
    void scrollToTop() {
      final controller = context
              .findAncestorStateOfType<_ScrollToTopScopeState>()
              ?._controller ??
          PrimaryScrollController.maybeOf(context);
      if (controller != null) scrollControllerToTop(controller);
    }

    // 标题本身已有跳转时，先区分单/双击，避免首击就离开当前列表。
    if (onTap != null) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onDoubleTap: scrollToTop,
        child: child,
      );
    }
    return DoubleTapToTop(onDoubleTap: scrollToTop, child: child);
  }
}
