part of 'home_content.dart';

extension _HomeArrival on _HomeContentState {
  /// How far down the field of characters reaches, as a share of the screen,
  /// and how strong it is (a share of the ink): faint, a texture behind the
  /// wallet, thinned out before the lock.
  static const double _asciiShare = 0.36;
  static const double _asciiStrength = 0.14;

  /// The field of characters across the top of home, as on Welcome. It
  /// arrives with the rest of home: on the first home, where the ring passes.
  Widget _asciiTop() {
    final c = context.colors;
    return IgnorePointer(
      child: TickerMode(
        enabled: _shown,
        child: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: double.infinity,
            height: MediaQuery.sizeOf(context).height * _asciiShare,
            child: AsciiField(
              color: c.ink.withValues(alpha: _asciiStrength),
              // Quieter behind the clock and the status icons.
              quietTop: MediaQuery.paddingOf(context).top + VaultSpace.md,
            ),
          ),
        ),
      ),
    );
  }

  /// Where the lock is on screen: where the first home's ring starts.
  Offset get _lockCentre =>
      _slotRect?.center ?? Offset(_viewport.width / 2, _viewport.height * 0.4);

  /// How far the ring must run to have passed every corner of the screen.
  double get _waveReach {
    final o = _lockCentre;
    final far = math.max(
      math.max(o.distance, (o - Offset(_viewport.width, 0)).distance),
      math.max(
        (o - Offset(0, _viewport.height)).distance,
        (o - _viewport.bottomRight(Offset.zero)).distance,
      ),
    );
    return far + HomeIntroMotion.waveEdge;
  }

  /// On the first home, home is shown only where the ring has passed: out
  /// from the lock, with a soft edge. Nothing of it can be touched before
  /// the lock lands.
  Widget _revealed(Widget layout) {
    if (!_intro) return layout;
    return AnimatedBuilder(
      animation: _arrival,
      child: layout,
      builder: (context, child) {
        final wave = _ready ? HomeIntroMotion.waveAt(_arrivalTime) : null;
        if (wave != null && wave >= 1) return child!;
        final radius = (wave ?? 0) * _waveReach;
        return IgnorePointer(
          ignoring: wave == null,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => radius < 1
                ? const LinearGradient(
                    colors: [Colors.transparent, Colors.transparent],
                  ).createShader(bounds)
                : RadialGradient(
                    center: Alignment(
                      (_lockCentre.dx / bounds.width) * 2 - 1,
                      (_lockCentre.dy / bounds.height) * 2 - 1,
                    ),
                    radius: radius / bounds.shortestSide,
                    colors: const [
                      Colors.white,
                      Colors.white,
                      Colors.transparent,
                    ],
                    stops: [
                      0,
                      math.max(0, 1 - HomeIntroMotion.waveEdge / radius),
                      1,
                    ],
                  ).createShader(bounds),
            child: child,
          ),
        );
      },
    );
  }

  /// The ring itself: a soft band in the ink running out from the lock as
  /// it lands, fading as it goes.
  Widget _shockRing() {
    final c = context.colors;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _arrival,
        builder: (context, _) {
          final wave = _ready ? HomeIntroMotion.waveAt(_arrivalTime) : null;
          if (wave == null || wave >= 1) return const SizedBox.shrink();
          return CustomPaint(
            painter: _ShockRing(
              centre: _lockCentre,
              radius: wave * _waveReach - HomeIntroMotion.waveEdge / 2,
              color: c.ink.withValues(alpha: 0.12 * (1 - wave)),
            ),
          );
        },
      ),
    );
  }
}

/// A soft ring of [color] at [radius] around [centre]: the first home's
/// wave, as it runs out from the lock.
class _ShockRing extends CustomPainter {
  const _ShockRing({
    required this.centre,
    required this.radius,
    required this.color,
  });

  final Offset centre;
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (radius <= 0) return;
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = HomeIntroMotion.ringWidth
        ..color = color
        ..maskFilter = const MaskFilter.blur(
          BlurStyle.normal,
          HomeIntroMotion.ringSoftness,
        ),
    );
  }

  @override
  bool shouldRepaint(_ShockRing old) =>
      old.centre != centre || old.radius != radius || old.color != color;
}
