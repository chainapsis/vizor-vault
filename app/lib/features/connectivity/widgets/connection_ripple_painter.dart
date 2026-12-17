part of 'connection_signal_panel.dart';

class _RipplePainter extends CustomPainter {
  _RipplePainter({
    required this.wave,
    required this.presence,
    required this.still,
    required this.amber,
  }) : super(repaint: Listenable.merge([wave, presence]));

  final Animation<double> wave;
  final Animation<double> presence;

  /// Reduced motion: the ripples are drawn, but hold their place.
  final bool still;

  /// The warning's own amber: the disc, and the ripples at their strongest.
  final Color amber;

  static const int _count = 4;

  /// The disc's radius, which is where each ripple sets out from.
  static const double _start = 42;

  /// How strong a ripple is as it leaves the disc.
  static const double _strength = 0.34;

  /// How far above the panel's lower edge the ripples start to fade, so
  /// they are never cut off by it: on a sheet the panel's edge is nothing
  /// but where the words begin.
  static const double _foot = 40;

  @override
  void paint(Canvas canvas, Size size) {
    // The ripples run past the panel's edges; nothing is drawn beyond them.
    canvas.clipRect(Offset.zero & size);
    final centre = size.center(Offset.zero);

    // Offline: a little light at the centre of the green.
    final glow = (1 - presence.value).clamp(0.0, 1.0);
    if (glow > 0) {
      final reach = size.longestSide * 0.62;
      canvas.drawCircle(
        centre,
        reach,
        Paint()
          ..shader = RadialGradient(
            colors: [
              Colors.white.withValues(alpha: 0.2 * glow),
              Colors.white.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: centre, radius: reach)),
      );
    }

    // The ripples and the disc have the upper half of the way between
    // offline and online.
    final shown = ((presence.value - 0.5) * 2).clamp(0.0, 1.0);
    if (shown <= 0) return;
    // Far enough to pass every corner, and faded out before it gets there.
    final end =
        math.sqrt(size.width * size.width + size.height * size.height) / 2;
    final time = still ? 0.12 : wave.value;
    final paint = Paint();
    final panel = Offset.zero & size;
    canvas.saveLayer(panel, Paint());
    for (var i = 0; i < _count; i++) {
      final life = (time + i / _count) % 1.0;
      // Arrives over its first moments, so a new ripple never pops in.
      final arrive = (life / 0.08).clamp(0.0, 1.0);
      final fade = math.pow(1 - life, 1.6).toDouble();
      paint.color = amber.withValues(alpha: _strength * arrive * fade * shown);
      canvas.drawCircle(centre, _start + (end - _start) * life, paint);
    }
    // The middle one, which stays: the amber at full strength.
    canvas.drawCircle(
      centre,
      _start,
      Paint()..color = amber.withValues(alpha: shown),
    );
    canvas.drawRect(
      panel,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.white, Colors.white, Colors.transparent],
          stops: [0, (1 - _foot / size.height).clamp(0.0, 1.0), 1],
        ).createShader(panel),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RipplePainter old) =>
      old.wave != wave ||
      old.presence != presence ||
      old.still != still ||
      old.amber != amber;
}
