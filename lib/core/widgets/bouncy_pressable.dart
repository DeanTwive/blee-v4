import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Elite micro-interaction widget: delivers tactile physical spring compression
/// and subtle haptics on press down, elevating UI feel to Apple/Nike standards.
///
/// - When [onTap] is `null` (e.g., wrapping a Material button), uses a
///   non-competing [Listener] so it never fights the gesture arena or
///   double-fires callbacks.
/// - When [onTap] is non-null (e.g., a standalone tappable card), wraps a
///   [GestureDetector] in [Semantics] (`button: true`) and invokes [onTap].
class BouncyPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double shrinkScale;
  final Duration duration;
  final bool enableHaptics;

  const BouncyPressable({
    super.key,
    required this.child,
    this.onTap,
    this.shrinkScale = 0.96,
    this.duration = const Duration(milliseconds: 140),
    this.enableHaptics = true,
  });

  @override
  State<BouncyPressable> createState() => _BouncyPressableState();
}

class _BouncyPressableState extends State<BouncyPressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _scaleAnimation;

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
  void dispose() {
    _scaleAnimation.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onPressDown() {
    if (widget.enableHaptics) {
      HapticFeedback.lightImpact();
    }
    _controller.reverse();
  }

  void _onPressUp() {
    _controller.forward();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    if (disableAnimations) {
      if (widget.onTap == null) return widget.child;
      return Semantics(
        button: true,
        enabled: true,
        child: GestureDetector(
          onTap: () {
            if (widget.enableHaptics) {
              HapticFeedback.lightImpact();
            }
            widget.onTap?.call();
          },
          behavior: HitTestBehavior.opaque,
          child: widget.child,
        ),
      );
    }

    final animatedChild = AnimatedBuilder(
      animation: _scaleAnimation,
      builder: (context, child) => Transform.scale(
        scale: _scaleAnimation.value,
        child: child,
      ),
      child: widget.child,
    );

    if (widget.onTap == null) {
      return Listener(
        onPointerDown: (_) => _onPressDown(),
        onPointerUp: (_) => _onPressUp(),
        onPointerCancel: (_) => _onPressUp(),
        child: animatedChild,
      );
    }

    return Semantics(
      button: true,
      enabled: true,
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => _onPressDown(),
        onTapUp: (_) => _onPressUp(),
        onTapCancel: _onPressUp,
        behavior: HitTestBehavior.opaque,
        child: animatedChild,
      ),
    );
  }
}
