// Adapted from Nikita’s Vault UI: lib/core/widgets/result_badge.dart.
// Source SHA-256: 81a6a79426755f8c13fbfcc50306afea97dcc1e2f9d60e97cc54f0d32af8885b.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/vault_icons.dart';

enum ResultTone { ok, warn, danger, neutral }

/// Large result mark with a single fill, perimeter and glyph entrance.
class ResultBadge extends StatefulWidget {
  const ResultBadge({
    super.key,
    required this.tone,
    this.size = 72,
    this.icon,
    this.glyphDelay,
  });

  final ResultTone tone;
  final double size;
  final IconData? icon;

  /// Preserve a presentation's glyph timing when its palette changes.
  final Duration? glyphDelay;

  @override
  State<ResultBadge> createState() => _ResultBadgeState();
}

class _ResultBadgeState extends State<ResultBadge>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: VaultMotion.entrance,
  );
  bool? _reduced;

  bool get _active =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = VaultMotion.reduced(context);
    final firstPresentation = _reduced == null;
    _reduced = reduced;
    if (reduced || !_active) {
      _settle();
    } else if (firstPresentation) {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(ResultBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tone == widget.tone &&
        oldWidget.icon == widget.icon &&
        oldWidget.glyphDelay == widget.glyphDelay) {
      return;
    }
    // A replacement must never complete the old result's glyph or replay its
    // unfinished entrance. A later, settled result can have a new entrance.
    if (_controller.isAnimating || (_reduced ?? false) || !_active) {
      _settle();
    } else {
      _controller.forward(from: 0);
    }
  }

  void _settle() {
    _controller.stop();
    _controller.value = 1;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _settle();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted) return;
    _reduced = VaultMotion.reduced(context);
    if (_reduced!) _settle();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (Color bg, Color fg, IconData icon) = switch (widget.tone) {
      ResultTone.ok => (c.okSoft, c.ok, VaultIcons.check),
      ResultTone.warn => (c.warn, c.onWarn, VaultIcons.alert),
      ResultTone.danger => (c.dangerSoft, c.danger, VaultIcons.close),
      ResultTone.neutral => (c.surfaceSunken, c.inkSecondary, VaultIcons.more),
    };
    final glyph = widget.icon ?? icon;
    return SizedBox.square(
      dimension: widget.size,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            final elapsed =
                _controller.value * VaultMotion.entrance.inMilliseconds;
            return CustomPaint(
              painter: _ResultDisc(bg, fg, elapsed),
              child: Center(
                child: SizedBox.square(
                  dimension: widget.size * .5,
                  child: _glyph(glyph, elapsed, child!),
                ),
              ),
            );
          },
          child: Icon(glyph, size: widget.size * .5, color: fg),
        ),
      ),
    );
  }

  Widget _glyph(IconData icon, double elapsed, Widget child) {
    final quick = VaultMotion.quick.inMilliseconds.toDouble();
    final stagger = VaultMotion.stagger.inMilliseconds.toDouble();
    final start =
        widget.glyphDelay?.inMilliseconds.toDouble() ??
        (widget.tone == ResultTone.ok || widget.tone == ResultTone.neutral
            ? stagger * 2
            : stagger);
    final secondStroke =
        icon == VaultIcons.close && widget.tone == ResultTone.danger
        ? stagger
        : 0;
    if (elapsed >= start + quick + secondStroke) return child;
    final progress = _progress(elapsed, start, quick);
    if (icon == VaultIcons.more) {
      return Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < 3; i++)
            Opacity(
              opacity: _progress(elapsed, stagger * (2 + i), stagger * 2),
              child: ClipRect(
                clipper: _GlyphRegion(Rect.fromLTWH(i / 3, 0, 1 / 3, 1)),
                child: child,
              ),
            ),
        ],
      );
    }
    if (icon == VaultIcons.infoI) {
      // Keep the neutral mark's stroke reveal, start, duration and easing.
      // Only the reveal bands follow the replacement font glyph's stem/dot.
      return ClipPath(
        clipper: _StrokeReveal([
          _Stroke(
            const [Offset(.5, .42), Offset(.5, .84)],
            progress,
            radius: .08,
          ),
          _Stroke(
            const [Offset(.5, .18), Offset(.5, .20)],
            progress,
            radius: .10,
          ),
        ]),
        child: child,
      );
    }
    if (icon == VaultIcons.check || icon == VaultIcons.close) {
      final strokes = icon == VaultIcons.check
          ? [
              _Stroke(const [
                Offset(.20, .48),
                Offset(.40, .68),
                Offset(.79, .29),
              ], progress),
            ]
          : [
              _Stroke(const [Offset(.26, .26), Offset(.74, .74)], progress),
              _Stroke(
                const [Offset(.74, .26), Offset(.26, .74)],
                _progress(
                  elapsed,
                  start + (widget.tone == ResultTone.danger ? stagger : 0),
                  quick,
                ),
              ),
            ];
      return ClipPath(clipper: _StrokeReveal(strokes), child: child);
    }
    if (icon == VaultIcons.alert) {
      return Stack(
        fit: StackFit.expand,
        children: [
          ClipRect(
            clipper: const _GlyphRegion(Rect.fromLTWH(0, 0, 1, .66)),
            child: ClipPath(
              clipper: _StrokeReveal([
                _Stroke(
                  const [Offset(.5, .22), Offset(.5, .61)],
                  progress,
                  radius: .10,
                ),
              ]),
              child: child,
            ),
          ),
          Opacity(
            opacity: progress,
            child: ClipRect(
              clipper: const _GlyphRegion(Rect.fromLTWH(0, .66, 1, .34)),
              child: child,
            ),
          ),
        ],
      );
    }
    return Opacity(opacity: progress, child: child);
  }
}

double _progress(double elapsed, double start, double duration) => VaultMotion
    .easeOut
    .transform(((elapsed - start) / duration).clamp(0.0, 1.0));

class _ResultDisc extends CustomPainter {
  const _ResultDisc(this.fill, this.ink, this.elapsed);
  final Color fill, ink;
  final double elapsed;

  @override
  void paint(Canvas canvas, Size size) {
    final quick = VaultMotion.quick.inMilliseconds.toDouble();
    final base = VaultMotion.base.inMilliseconds.toDouble();
    final end = VaultMotion.entrance.inMilliseconds.toDouble();
    final center = size.center(Offset.zero);
    canvas.drawCircle(
      center,
      size.shortestSide / 2,
      Paint()
        ..color = fill.withValues(alpha: fill.a * _progress(elapsed, 0, quick)),
    );
    if (elapsed >= end) return;
    canvas.drawArc(
      (Offset.zero & size).deflate(2),
      -math.pi / 2,
      math.pi * 2 * _progress(elapsed, 0, base),
      false,
      Paint()
        ..color = ink.withValues(
          alpha: ink.a * .24 * (1 - _progress(elapsed, base, end - base)),
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ResultDisc old) =>
      old.fill != fill || old.ink != ink || old.elapsed != elapsed;
}

/// Normalized reveal bands fitted to the existing Material Symbols glyphs.
class _Stroke {
  const _Stroke(this.points, this.progress, {this.radius = .043});
  final List<Offset> points;
  final double progress, radius;
}

/// Reveals the existing font glyph; it does not replace its product outline.
class _StrokeReveal extends CustomClipper<Path> {
  const _StrokeReveal(this.strokes);
  final List<_Stroke> strokes;

  @override
  Path getClip(Size size) {
    if (strokes.every((stroke) => stroke.progress == 1)) {
      return Path()..addRect(Offset.zero & size);
    }
    final reveal = Path();
    for (final stroke in strokes) {
      if (stroke.progress <= 0) continue;
      final radius = size.shortestSide * stroke.radius;
      final points = stroke.points
          .map((p) => Offset(p.dx * size.width, p.dy * size.height))
          .toList();
      final total = List.generate(
        points.length - 1,
        (i) => (points[i + 1] - points[i]).distance,
      ).fold(0.0, (a, b) => a + b);
      var remaining = total * stroke.progress;
      for (var i = 0; i < points.length - 1 && remaining > 0; i++) {
        final start = points[i], delta = points[i + 1] - start;
        final length = delta.distance;
        final end = start + delta * (remaining / length).clamp(0.0, 1.0);
        final normal = Offset(-delta.dy, delta.dx) / length * radius;
        reveal
          ..addPolygon([
            start - normal,
            end - normal,
            end + normal,
            start + normal,
          ], true)
          ..addOval(Rect.fromCircle(center: start, radius: radius))
          ..addOval(Rect.fromCircle(center: end, radius: radius));
        remaining -= length;
      }
    }
    return reveal;
  }

  @override
  bool shouldReclip(_StrokeReveal old) {
    if (old.strokes.length != strokes.length) return true;
    for (var i = 0; i < strokes.length; i++) {
      if (old.strokes[i].progress != strokes[i].progress ||
          old.strokes[i].radius != strokes[i].radius ||
          old.strokes[i].points != strokes[i].points) {
        return true;
      }
    }
    return false;
  }
}

class _GlyphRegion extends CustomClipper<Rect> {
  const _GlyphRegion(this.region);
  final Rect region;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(
    region.left * size.width,
    region.top * size.height,
    region.width * size.width,
    region.height * size.height,
  );
  @override
  bool shouldReclip(_GlyphRegion old) => old.region != region;
}
