import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Animates a section leaf detaching from the vine, gently swaying downward,
/// and fading out before notifying [onEnd] at most once.
///
/// Designed to wrap an entire leaf widget inside a `Positioned` slot.
class FallingSectionLeaf extends StatefulWidget {
  const FallingSectionLeaf({
    super.key,
    required this.falling,
    required this.onEnd,
    required this.child,
  });

  /// Whether this leaf is currently detaching and falling.
  final bool falling;

  /// Invoked at most once after the fall completes (or immediately after the
  /// current frame when reduced motion is enabled).
  final VoidCallback? onEnd;

  /// The full leaf subtree to animate.
  final Widget child;

  /// Total duration of the natural leaf fall animation.
  static const Duration duration = Duration(milliseconds: 780);

  @override
  State<FallingSectionLeaf> createState() => _FallingSectionLeafState();
}

class _FallingSectionLeafState extends State<FallingSectionLeaf>
    with SingleTickerProviderStateMixin {
  static const double _maxDrop = 148.0;
  static const double _maxSway = 22.0;
  static const double _fadeStart = 0.56;

  late final AnimationController _controller;
  bool _disableAnimations = false;
  bool _hasStartedDependencies = false;
  bool _didFireOnEnd = false;
  bool _completionScheduled = false;
  int _fallToken = 0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: FallingSectionLeaf.duration,
    );
    _controller.addStatusListener(_handleStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool disable = MediaQuery.disableAnimationsOf(context);
    final bool reducedMotionChanged =
        _hasStartedDependencies && disable != _disableAnimations;
    _disableAnimations = disable;

    if (!_hasStartedDependencies) {
      _hasStartedDependencies = true;
      if (widget.falling) {
        _startFall();
      }
    } else if (reducedMotionChanged && widget.falling && !_didFireOnEnd) {
      if (_disableAnimations) {
        _controller.stop();
        _controller.value = 1.0;
        _scheduleOnEndOnce();
      }
    }
  }

  @override
  void didUpdateWidget(FallingSectionLeaf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.falling && !oldWidget.falling) {
      _startFall();
    } else if (!widget.falling && oldWidget.falling) {
      _resetFall();
    }
  }

  void _startFall() {
    _fallToken++;
    _didFireOnEnd = false;
    _completionScheduled = false;
    if (_disableAnimations) {
      _controller.stop();
      _controller.value = 1.0;
      _scheduleOnEndOnce();
    } else {
      _controller.forward(from: 0.0);
    }
  }

  void _resetFall() {
    _fallToken++;
    _didFireOnEnd = false;
    _completionScheduled = false;
    _controller.stop();
    _controller.value = 0.0;
  }

  void _handleStatus(AnimationStatus status) {
    if (_disableAnimations) {
      return;
    }
    if (status == AnimationStatus.completed) {
      _fireOnEndOnce();
    }
  }

  void _scheduleOnEndOnce() {
    if (_didFireOnEnd || _completionScheduled) {
      return;
    }
    _completionScheduled = true;
    final int token = _fallToken;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || token != _fallToken || !widget.falling) {
        return;
      }
      _fireOnEndOnce();
    });
  }

  void _fireOnEndOnce() {
    if (_didFireOnEnd || !mounted || !widget.falling) {
      return;
    }
    _didFireOnEnd = true;
    _completionScheduled = false;
    widget.onEnd?.call();
  }

  @override
  void dispose() {
    _fallToken++;
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.falling) {
      return widget.child;
    }

    if (_disableAnimations) {
      return IgnorePointer(
        ignoring: true,
        child: Opacity(opacity: 0.0, child: widget.child),
      );
    }

    return IgnorePointer(
      ignoring: true,
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (BuildContext context, Widget? child) {
          final double t = _controller.value.clamp(0.0, 1.0);
          // Slight hesitation on detach followed by natural downward drift.
          final double dropProgress = Curves.easeInCubic.transform(
            (t * 0.92 + 0.08 * t * t).clamp(0.0, 1.0),
          );
          final double dy = _maxDrop * dropProgress;

          // Gentle damped side-to-side flutter resembling a falling vine leaf.
          final double swayEnvelope = math.sin(t * math.pi).clamp(0.0, 1.0);
          final double dx =
              math.sin(t * math.pi * 2.5) * _maxSway * (0.45 + 0.55 * swayEnvelope);

          // Soft pendulum tilt in phase with the horizontal sway plus a slight drift.
          final double angle =
              math.sin(t * math.pi * 2.5 - 0.55) * 0.19 * (0.4 + 0.6 * swayEnvelope) +
              0.12 * t;

          // Subtle scale recession during the final descent.
          final double scale = 1.0 - 0.08 * Curves.easeIn.transform(t);

          // Stay crisp during detachment and fade cleanly near the end.
          final double opacity;
          if (t <= _fadeStart) {
            opacity = 1.0;
          } else {
            final double fadeT =
                ((t - _fadeStart) / (1.0 - _fadeStart)).clamp(0.0, 1.0);
            opacity = 1.0 - Curves.easeIn.transform(fadeT);
          }

          return Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.rotate(
                angle: angle,
                child: Transform.scale(scale: scale, child: child),
              ),
            ),
          );
        },
      ),
    );
  }
}
