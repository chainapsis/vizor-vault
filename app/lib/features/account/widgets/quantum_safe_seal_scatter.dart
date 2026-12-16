part of 'quantum_safe_seal.dart';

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
