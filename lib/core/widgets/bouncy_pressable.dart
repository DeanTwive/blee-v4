import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Elite micro-interaction widget: delivers tactile physical spring compression
/// and subtle haptics on press down, elevating UI feel to Apple/Nike standards.
///
/// - When [enabled] is `false`, disables compression, opacity press feedback,
///   tap handling, and haptics.
/// - When [onTap] is `null` (e.g., wrapping a Material button), uses a
///   non-competing [Listener] so it never fights the gesture arena or
///   double-fires callbacks. Cancels compression and haptics if the pointer
///   drags more than 12px (preventing scroll starts from triggering press).
/// - When [onTap] is non-null (e.g., a standalone tappable card), wraps a
///   [GestureDetector] in [Semantics] (`button: true`) and invokes [onTap].
/// - Respects [MediaQuery.disableAnimationsOf] while still offering subtle
///   non-animated press opacity feedback.
class BouncyPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double shrinkScale;
  final Duration duration;
  final bool enableHaptics;
  final bool enabled;

  const BouncyPressable({
    super.key,
    required this.child,
    this.onTap,
    this.shrinkScale = 0.96,
    this.duration = const Duration(milliseconds: 140),
    this.enableHaptics = true,
    this.enabled = true,
  });

  @override
  State<BouncyPressable> createState() => _BouncyPressableState();
}

class _BouncyPressableState extends State<BouncyPressable>
    with SingleTickerProviderStateMixin {
  static const double _dragCancelSlopPx = 12.0;

  late final AnimationController _controller;
  late final CurvedAnimation _scaleAnimation;

  Offset? _pointerDownPos;
  bool _movedBeyondSlop = false;
  bool _isPressed = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      reverseDuration: widget.duration,
      value: 1.0,
      lowerBound: widget.shrinkScale,
      upperBound: 1.0,
    );
    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInQuad,
    );
  }

  @override
  void didUpdateWidget(covariant BouncyPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _resetPressState(animateBack: true);
    }
  }

  @override
  void dispose() {
    _scaleAnimation.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _setPressedVisual(bool pressed, {required bool reducedMotion}) {
    if (reducedMotion) {
      if (_isPressed != pressed && mounted) {
        setState(() => _isPressed = pressed);
      }
    } else {
      _isPressed = pressed;
      if (pressed) {
        _controller.reverse();
      } else {
        _controller.forward();
      }
    }
  }

  void _resetPressState({bool animateBack = false}) {
    _pointerDownPos = null;
    _movedBeyondSlop = false;
    if (_isPressed && mounted) {
      setState(() => _isPressed = false);
    } else {
      _isPressed = false;
    }
    if (animateBack) {
      _controller.forward();
    } else {
      _controller.value = 1.0;
    }
  }

  void _handlePointerDown(PointerDownEvent event, {required bool reducedMotion}) {
    if (!widget.enabled) return;
    _pointerDownPos = event.position;
    _movedBeyondSlop = false;
    _setPressedVisual(true, reducedMotion: reducedMotion);
  }

  void _handlePointerMove(PointerMoveEvent event, {required bool reducedMotion}) {
    if (!widget.enabled || _movedBeyondSlop || _pointerDownPos == null) return;
    if ((event.position - _pointerDownPos!).distance > _dragCancelSlopPx) {
      _movedBeyondSlop = true;
      _pointerDownPos = null;
      _setPressedVisual(false, reducedMotion: reducedMotion);
    }
  }

  void _handlePointerUp(PointerUpEvent event, {required bool reducedMotion}) {
    if (!widget.enabled) return;
    final shouldFireHaptic =
        !_movedBeyondSlop && _pointerDownPos != null && widget.enableHaptics;
    _pointerDownPos = null;
    _movedBeyondSlop = false;
    _setPressedVisual(false, reducedMotion: reducedMotion);
    if (shouldFireHaptic) {
      HapticFeedback.lightImpact();
    }
  }

  void _handlePointerCancel({required bool reducedMotion}) {
    _pointerDownPos = null;
    _movedBeyondSlop = false;
    _setPressedVisual(false, reducedMotion: reducedMotion);
  }

  void _handleTapDown({required bool reducedMotion}) {
    if (!widget.enabled) return;
    _setPressedVisual(true, reducedMotion: reducedMotion);
  }

  void _handleTapUp({required bool reducedMotion}) {
    if (!widget.enabled) return;
    _setPressedVisual(false, reducedMotion: reducedMotion);
  }

  void _handleTapCancel({required bool reducedMotion}) {
    _setPressedVisual(false, reducedMotion: reducedMotion);
  }

  void _handleTap() {
    if (!widget.enabled) return;
    if (widget.enableHaptics) {
      HapticFeedback.lightImpact();
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      if (widget.onTap == null) return widget.child;
      return Semantics(
        button: true,
        enabled: false,
        child: widget.child,
      );
    }

    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final feedbackChild = disableAnimations
        ? Opacity(
            opacity: _isPressed ? 0.78 : 1.0,
            child: widget.child,
          )
        : AnimatedBuilder(
            animation: _scaleAnimation,
            builder: (context, child) => Transform.scale(
              scale: _scaleAnimation.value,
              child: child,
            ),
            child: widget.child,
          );

    if (widget.onTap == null) {
      return Listener(
        onPointerDown: (e) =>
            _handlePointerDown(e, reducedMotion: disableAnimations),
        onPointerMove: (e) =>
            _handlePointerMove(e, reducedMotion: disableAnimations),
        onPointerUp: (e) =>
            _handlePointerUp(e, reducedMotion: disableAnimations),
        onPointerCancel: (_) =>
            _handlePointerCancel(reducedMotion: disableAnimations),
        child: feedbackChild,
      );
    }

    return Semantics(
      button: true,
      enabled: true,
      child: GestureDetector(
        onTap: _handleTap,
        onTapDown: (_) => _handleTapDown(reducedMotion: disableAnimations),
        onTapUp: (_) => _handleTapUp(reducedMotion: disableAnimations),
        onTapCancel: () => _handleTapCancel(reducedMotion: disableAnimations),
        behavior: HitTestBehavior.opaque,
        child: feedbackChild,
      ),
    );
  }
}
