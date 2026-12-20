import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/theme.dart';

/// The way the raised key slides up: behind the key, a little wider than it,
/// a soft band of light rises from below it and dissolves as it goes, the
/// way the key goes. Nothing else is drawn: no band at rest, no box.
///
/// Its sides are sharp, like a slot; its top and bottom fade into the page.
/// With Reduce Motion nothing moves, so nothing is drawn.
class KeyLane extends StatefulWidget {
  const KeyLane({super.key, this.opacity = 1});
  final double opacity;

  /// Wider than the key (about 83pt) by a margin either side.
  static const double width = 128;

  /// How far the top and bottom fade into the page.
  static const double fade = 36;

  /// One rise of the glint, and the rest before the next.
  static const Duration period = Duration(milliseconds: 1800);

  /// Holds the glint still. Tests set it once (in
  /// `test/flutter_test_config.dart`), so screens showing it can settle.
  @visibleForTesting
  static bool debugDisableMotion = false;

  @override
  State<KeyLane> createState() => _KeyLaneState();
}

class _KeyLaneState extends State<KeyLane> with SingleTickerProviderStateMixin {
  /// The band at its brightest, as a share of the ink: soft.
  static const double _glint = 0.07;

  late final AnimationController _rise = AnimationController(
    vsync: this,
    duration: KeyLane.period,
  );

  bool get _still => KeyLane.debugDisableMotion || VaultMotion.reduced(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_still) {
      _rise.stop();
    } else if (!_rise.isAnimating) {
      _rise.repeat();
    }
  }

  @override
  void dispose() {
    _rise.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ExcludeSemantics(
      child: SizedBox(
        width: KeyLane.width,
        // Top and bottom melt into the page; the sides stay sharp.
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) {
            final edge = (KeyLane.fade / bounds.height).clamp(0.0, 0.5);
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0, edge, 1 - edge, 1],
            ).createShader(bounds);
          },
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _LanePainter(
                rise: _rise,
                still: _still,
                glint: c.ink.withValues(alpha: _glint * widget.opacity),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LanePainter extends CustomPainter {
  _LanePainter({required this.rise, required this.still, required this.glint})
    : super(repaint: rise);

  final Animation<double> rise;
  final bool still;
  final Color glint;

  /// Share of a period spent rising; the rest is a short pause.
  static const double _riseShare = 0.8;

  /// The band's height, as a share of the lane's.
  static const double _band = 0.55;

  @override
  void paint(Canvas canvas, Size size) {
    if (still) return;
    final lane = Offset.zero & size;
    // From under the bottom edge to over the top, at an even pace.
    final p = (rise.value / _riseShare).clamp(0.0, 1.0);
    // It comes up out of nothing, then dissolves on the way up.
    final shown = _smooth(0, 0.18, p) * (1 - _smooth(0.3, 1, p));
    if (shown <= 0) return;
    final band = size.height * _band;
    final centre = size.height + band / 2 - p * (size.height + band);
    final glow = Rect.fromLTWH(0, centre - band / 2, size.width, band);
    final peak = glint.withValues(alpha: glint.a * shown);
    final clear = glint.withValues(alpha: 0);
    canvas.drawRect(
      glow.intersect(lane),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          // Soft all the way through: no edge to the band anywhere.
          colors: [
            clear,
            peak.withValues(alpha: peak.a * 0.5),
            peak,
            peak.withValues(alpha: peak.a * 0.5),
            clear,
          ],
          stops: const [0, 0.28, 0.5, 0.72, 1],
        ).createShader(glow),
    );
  }

  static double _smooth(double from, double to, double value) {
    final t = ((value - from) / (to - from)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  @override
  bool shouldRepaint(_LanePainter old) =>
      old.still != still || old.glint != glint;
}
