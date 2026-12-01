import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/theme.dart';

/// The padlock's outline in a flat grey, held where the lock will be while
/// it loads, with a band of light passing over it. It says "the lock is
/// coming", in the lock's own shape and place, so the lock arriving changes
/// nothing about the page but its finish.
///
/// Drawn in home's lock slot ([LockSkeleton.slot]), on the lock's measured
/// silhouette: the body reaches a little past the slot on both sides, as the
/// 3D lock does. Still with Reduce Motion.
class LockSkeleton extends StatefulWidget {
  const LockSkeleton({super.key});

  /// The slot home frames the lock into.
  static const Size slot = Size(186, 286);

  /// One pass of the band of light.
  static const Duration period = Duration(milliseconds: 1500);

  /// Holds the band still. Tests set it once (in
  /// `test/flutter_test_config.dart`), so screens showing it can settle.
  @visibleForTesting
  static bool debugDisableMotion = false;

  @override
  State<LockSkeleton> createState() => _LockSkeletonState();
}

class _LockSkeletonState extends State<LockSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: LockSkeleton.period,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still =
        LockSkeleton.debugDisableMotion || VaultMotion.reduced(context);
    if (still) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // A grey a step off the page, and a lighter one passing over it.
    final base = c.isDark ? c.surfaceSunken : c.surfacePressed;
    final light = c.isDark ? c.surfacePressed : c.surface;
    final still =
        LockSkeleton.debugDisableMotion || VaultMotion.reduced(context);
    return ExcludeSemantics(
      child: SizedBox.fromSize(
        size: LockSkeleton.slot,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _LockOutline(
              sweep: _sweep,
              base: base,
              light: light,
              still: still,
            ),
          ),
        ),
      ),
    );
  }
}

class _LockOutline extends CustomPainter {
  _LockOutline({
    required this.sweep,
    required this.base,
    required this.light,
    required this.still,
  }) : super(repaint: sweep);

  final Animation<double> sweep;
  final Color base;
  final Color light;
  final bool still;

  // The lock's silhouette in the slot, in points, from the 3D lock as home
  // frames it: a shackle 21pt thick whose outer edge runs from x 17 to 170
  // and peaks at the slot's top, over a body from y 136 to the slot's foot
  // that reaches 10pt past the slot on each side.
  static const double _bar = 21;
  static const double _shackleLeft = 17 + _bar / 2;
  static const double _shackleRight = 170 - _bar / 2;
  static const double _shackleTop = _bar / 2;
  static const Rect _body = Rect.fromLTRB(-10, 136, 196, 286);
  static const double _bodyCorner = 18;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = base;
    if (!still) {
      // A soft diagonal band, crossing from the left edge to past the right
      // once a period.
      final bounds = Rect.fromLTRB(_body.left, 0, _body.right, size.height);
      final at = -0.4 + 1.8 * sweep.value;
      paint.shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [base, light, base],
        stops: [
          (at - 0.18).clamp(0.0, 1.0),
          at.clamp(0.0, 1.0),
          (at + 0.18).clamp(0.0, 1.0),
        ],
      ).createShader(bounds);
    }

    // The shackle: an arch over two legs that run down into the body.
    final radius = (_shackleRight - _shackleLeft) / 2;
    final centre = Offset(
      (_shackleLeft + _shackleRight) / 2,
      _shackleTop + radius,
    );
    final shackle = Path()
      ..moveTo(_shackleLeft, _body.top + _bodyCorner)
      ..lineTo(_shackleLeft, centre.dy)
      ..arcTo(
        Rect.fromCircle(center: centre, radius: radius),
        math.pi,
        math.pi,
        false,
      )
      ..lineTo(_shackleRight, _body.top + _bodyCorner);
    canvas.drawPath(
      shackle,
      Paint()
        ..color = paint.color
        ..shader = paint.shader
        ..style = PaintingStyle.stroke
        ..strokeWidth = _bar,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(_body, const Radius.circular(_bodyCorner)),
      paint,
    );
  }

  @override
  bool shouldRepaint(_LockOutline old) =>
      old.base != base || old.light != light || old.still != still;
}
