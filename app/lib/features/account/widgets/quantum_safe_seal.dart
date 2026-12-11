import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/pressable.dart';

/// Covers the Quantum-Safe address plate until its display is adopted.
///
/// The hexagon stays still while light leaks from behind it. When [opening]
/// turns true the hexagon turns a sixth of a revolution, then the plate
/// breaks into small squares that drift outward, uncovering the address
/// underneath. It reports [onOpened] once, when nothing of it is left.
/// The seal never draws or holds address data.
class QuantumSafeSeal extends StatefulWidget {
  const QuantumSafeSeal({
    super.key,
    required this.label,
    required this.opening,
    required this.onOpened,
    this.semanticLabel,
    this.onPressed,
    this.identifier,
  });

  final String label;
  final String? semanticLabel;
  final bool opening;
  final VoidCallback onOpened;
  final VoidCallback? onPressed;
  final String? identifier;

  static const shaderAsset = 'shaders/quantum_safe_seal.frag';
  static const openDuration = Duration(milliseconds: 1600);

  /// Holds the light still and opens at once, so tests can settle.
  @visibleForTesting
  static bool debugDisableMotion = false;

  @override
  State<QuantumSafeSeal> createState() => _QuantumSafeSealState();
}

class _QuantumSafeSealState extends State<QuantumSafeSeal>
    with TickerProviderStateMixin {
  static ui.FragmentProgram? _program;

  late final Ticker _clock = createTicker(_tick);
  late final ValueNotifier<double> _time = ValueNotifier(0);
  late final AnimationController _open = AnimationController(
    vsync: this,
    duration: QuantumSafeSeal.openDuration,
  )..addStatusListener(_onOpenStatus);
  ui.FragmentShader? _shader;
  bool _reported = false;
  bool _fading = false;

  bool get _still =>
      QuantumSafeSeal.debugDisableMotion || VaultMotion.reduced(context);

  @override
  void initState() {
    super.initState();
    final program = _program;
    if (program != null) {
      _shader = program.fragmentShader();
    } else {
      ui.FragmentProgram.fromAsset(QuantumSafeSeal.shaderAsset).then((loaded) {
        _program = loaded;
        if (!mounted) return;
        setState(() => _shader = loaded.fragmentShader());
        _sync();
      }, onError: (Object _, StackTrace _) {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(QuantumSafeSeal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.opening && oldWidget.opening) {
      _open.reset();
      _reported = false;
      _fading = false;
    }
    _sync();
  }

  @override
  void dispose() {
    _clock.dispose();
    _open.dispose();
    _time.dispose();
    _shader?.dispose();
    super.dispose();
  }

  void _sync() {
    final still = _still;
    final run = !still && _shader != null;
    if (run && !_clock.isActive) {
      _clock.start();
    } else if (!run && _clock.isActive) {
      _clock.stop();
    }
    if (still) _time.value = 0;
    if (widget.opening && !_open.isAnimating && !_reported && !_fading) {
      if (QuantumSafeSeal.debugDisableMotion) {
        _fading = true;
        SchedulerBinding.instance.addPostFrameCallback((_) => _report());
      } else if (still) {
        // Reduce Motion: a short fade instead of the turn and the scatter.
        _fading = true;
      } else {
        _open.forward(from: 0);
      }
    }
  }

  void _tick(Duration elapsed) =>
      _time.value = elapsed.inMicroseconds / Duration.microsecondsPerSecond;

  void _onOpenStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _report();
  }

  void _report() {
    if (_reported || !mounted || !widget.opening) return;
    _reported = true;
    widget.onOpened();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    final colors = context.colors;
    final light = !colors.isDark;
    final plate = shader == null
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: light ? colors.surface : const Color(0xFF0F0F11),
              borderRadius: const BorderRadius.all(Radius.circular(24)),
            ),
          )
        : CustomPaint(
            painter: _SealPainter(shader, _time, _open, light: light),
            child: const SizedBox.expand(),
          );
    final idle = !widget.opening;
    final seal = Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        plate,
        AnimatedOpacity(
          opacity: idle ? 1 : 0,
          duration: _still ? Duration.zero : VaultMotion.feedback,
          // The label wraps inside the hexagon rather than shrinking.
          child: LayoutBuilder(
            builder: (context, box) => Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * .6),
                child: _SealLabel(widget.label),
              ),
            ),
          ),
        ),
      ],
    );
    final faded = AnimatedOpacity(
      opacity: _fading ? 0 : 1,
      duration: const Duration(milliseconds: 100),
      onEnd: _fading ? _report : null,
      child: seal,
    );
    return ExcludeSemantics(
      excluding: !idle,
      child: Pressable(
        identifier: widget.identifier,
        semanticLabel: widget.semanticLabel ?? widget.label,
        scale: 1,
        onPressed: idle ? widget.onPressed : null,
        child: faded,
      ),
    );
  }
}

class _SealLabel extends StatelessWidget {
  const _SealLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: context.type.callout.copyWith(
        color: context.colors.isDark
            ? const Color(0xFFD6D4E0)
            : context.colors.ink,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _SealPainter extends CustomPainter {
  _SealPainter(this.shader, this.time, this.open, {required this.light})
    : super(repaint: Listenable.merge([time, open]));

  final ui.FragmentShader shader;
  final ValueListenable<double> time;
  final Animation<double> open;
  final bool light;
  _Scatter? _scatter;

  static double _clamp(double v) => v.clamp(0.0, 1.0).toDouble();

  // Settles past its end and back, like a dial engaging.
  static double _back(double v) {
    const c1 = 1.4, c3 = c1 + 1;
    return 1 + c3 * math.pow(v - 1, 3) + c1 * math.pow(v - 1, 2);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final x = open.value;
    final boost = _clamp(x / .12) * (1 - _clamp((x - .4) / .2));
    final spin = _back(_clamp((x - .08) / .32)) * math.pi / 3;
    final scatter = (x - .42) / .28;
    var i = 0;
    void float(double value) => shader.setFloat(i++, value);
    float(size.width);
    float(size.height);
    float(time.value);
    float(boost);
    float(spin);
    float(1);
    float(1);
    float(light ? 1 : 0);
    final rect = Offset.zero & size;
    // The seal reaches a little past the plate it covers, so the QR plate's
    // own antialiased edge cannot show through as a light line.
    final cover = rect.inflate(_Scatter.bleed);
    final paint = Paint()..shader = shader;
    if (scatter <= 0) {
      canvas.drawRect(cover, paint);
      return;
    }
    final pieces = _scatter ??= _Scatter(size, light: light);
    canvas.saveLayer(cover, Paint());
    canvas.drawRect(cover, paint);
    canvas.drawPath(
      pieces.launched(scatter),
      Paint()..blendMode = BlendMode.dstOut,
    );
    canvas.restore();
    final drift = pieces.drift(x);
    // Modulating with white keeps each square's own color and alpha. The
    // squares stay inside the plate; past its edge they would read as stray
    // pixels on the page.
    if (drift != null) {
      canvas
        ..save()
        ..clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(24)))
        ..drawVertices(
          drift,
          BlendMode.modulate,
          Paint()..color = const Color(0xFFFFFFFF),
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_SealPainter old) =>
      old.shader != shader ||
      old.time != time ||
      old.open != open ||
      old.light != light;
}

/// The plate as small squares, each leaving at its own moment.
class _Scatter {
  _Scatter(Size size, {required bool light}) {
    final side = size.width;
    final n = math.max(1, (side / 6).round());
    final cell = side / n;
    final scale = 200 / side;
    final random = math.Random(1234567);
    final maxDistance = math.sqrt2 * side / 2;
    const cs = .5, sn = .8660254037844386; // the hexagon after its turn
    for (var row = 0; row < n; row++) {
      for (var col = 0; col < n; col++) {
        final cx = (col + .5) * cell, cy = (row + .5) * cell;
        final qx = cx - side / 2, qy = cy - side / 2;
        final order =
            math.min(1.0, math.sqrt(qx * qx + qy * qy) / maxDistance) * .72 +
            random.nextDouble() * .26;
        final angle = math.atan2(qy, qx) + (random.nextDouble() - .5) * .9;
        final speed = 50 + random.nextDouble() * 150;
        _pieces.add(
          _Piece(
            rect: Rect.fromLTWH(col * cell, row * cell, cell, cell),
            // Squares on the edge also take the seal's bleed with them.
            hole: Rect.fromLTRB(
              col == 0 ? -bleed : col * cell,
              row == 0 ? -bleed : row * cell,
              col == n - 1 ? side + bleed : (col + 1) * cell,
              row == n - 1 ? side + bleed : (row + 1) * cell,
            ),
            order: order,
            vx: math.cos(angle) * speed,
            vy: math.sin(angle) * speed - 25,
            life: .18 + random.nextDouble() * .1,
            size: cell * (.7 + random.nextDouble() * .5),
            color: _roundedRect(qx, qy, side)
                ? _colorAt(qx * scale, qy * scale, cs, sn, light: light)
                : null,
          ),
        );
      }
    }
    _pieces.sort((a, b) => a.order.compareTo(b.order));
  }

  final _pieces = <_Piece>[];

  /// How far the seal is drawn past the plate it covers, in logical pixels.
  static const bleed = 2.0;

  static bool _roundedRect(double x, double y, double side) {
    final qx = x.abs() - side / 2 + 24, qy = y.abs() - side / 2 + 24;
    final outside = math.sqrt(
      math.pow(math.max(qx, 0), 2) + math.pow(math.max(qy, 0), 2),
    );
    return outside + math.min(math.max(qx, qy), 0) - 24 <= 0;
  }

  static double _hexagon(double px, double py, double r) {
    var x = px.abs(), y = py.abs();
    const kx = -0.866025404, ky = 0.5, kz = 0.577350269;
    final d = 2 * math.min(kx * x + ky * y, 0);
    x -= d * kx;
    y -= d * ky;
    x -= x.clamp(-kz * r, kz * r);
    y -= r;
    return math.sqrt(x * x + y * y) * (y < 0 ? -1 : 1);
  }

  // A still estimate of the shader's color at a point.
  static Color _colorAt(
    double px,
    double py,
    double cs,
    double sn, {
    required bool light,
  }) {
    final bx = cs * px - sn * py, by = sn * px + cs * py;
    final sd = _hexagon(bx, by, 50) - 14;
    if (light) {
      final glow = sd < 0
          ? math.exp(sd / 13) * .225
          : (1 - math.exp(-1.3 * .9)) * math.exp(-sd / (18 * .9));
      // Pieces start a little deeper so they still show over the white QR.
      final g = math.max(.3, glow);
      return Color.from(
        alpha: 1,
        red: 1 - .353 * g,
        green: 1 - .376 * g,
        blue: 1 - .173 * g,
      );
    }
    if (sd < 0) {
      final rim = math.exp(sd / 13) * .45;
      return Color.fromARGB(
        255,
        (19 + rim * 45).round(),
        (19 + rim * 45).round(),
        (20 + rim * 57).round(),
      );
    }
    final h = math.exp(-sd / 18) * .9, w = math.min(1.0, h * h * 1.15);
    int channel(double base, double tint, double white) =>
        math.min(255, (base + h * (tint + white * w)).round());
    return Color.fromARGB(
      255,
      channel(15, 102, 153),
      channel(15, 97, 158),
      channel(17, 135, 120),
    );
  }

  Path launched(double scatter) {
    final path = Path();
    for (final piece in _pieces) {
      if (piece.order > scatter) break;
      path.addRect(piece.hole.inflate(.5));
    }
    return path;
  }

  ui.Vertices? drift(double x) {
    final positions = <Offset>[];
    final colors = <Color>[];
    for (final piece in _pieces) {
      final color = piece.color;
      if (color == null) continue;
      final launch = .42 + piece.order * .28;
      final age = (x - launch) / piece.life;
      if (age < 0) break;
      if (age >= 1) continue;
      final seconds =
          (x - launch) * QuantumSafeSeal.openDuration.inMilliseconds / 1000;
      final center =
          piece.rect.center +
          Offset(
            piece.vx * seconds,
            piece.vy * seconds - 30 * seconds * seconds,
          );
      // A square lifts off as large as the hole it leaves, so no ring of the
      // plate shows around it, then takes its own size.
      final hole = piece.rect.width + 1;
      final start = hole + (piece.size - hole) * math.min(1.0, age * 5);
      final half = start * (1 - .65 * age) / 2;
      final tinted = color.withValues(alpha: math.pow(1 - age, 1.4).toDouble());
      final a = center + Offset(-half, -half), b = center + Offset(half, -half);
      final c = center + Offset(half, half), d = center + Offset(-half, half);
      positions.addAll([a, b, c, a, c, d]);
      colors.addAll(List.filled(6, tinted));
    }
    if (positions.isEmpty) return null;
    return ui.Vertices(ui.VertexMode.triangles, positions, colors: colors);
  }
}

class _Piece {
  _Piece({
    required this.rect,
    required this.hole,
    required this.order,
    required this.vx,
    required this.vy,
    required this.life,
    required this.size,
    required this.color,
  });

  final Rect rect, hole;
  final double order, vx, vy, life, size;
  final Color? color;
}
