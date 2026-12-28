part of 'qr_frame_player.dart';

/// Square black modules, a four-module light quiet zone, and no interpolation.
class QrMatrixPainter extends CustomPainter {
  QrMatrixPainter(
    this.frame, {
    this.quietZoneOutside = 0,
    this.pixelRatio,
    this.background = Colors.white,
  });
  final QrFrame frame;

  /// Snap full-screen edges to physical pixels, including the quiet zone.
  final double? pixelRatio;

  /// The plate colour under the modules and quiet zone.
  final Color background;

  /// White space already provided outside this painter, in logical pixels.
  final double quietZoneOutside;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final side = math.min(size.width, size.height);
    // Account plates include their quiet zone. Small matrices still reserve
    // four complete modules per side instead of stretching into that margin.
    var step = side / (frame.size + 8);
    var inset = 4 * step;
    if (quietZoneOutside > 0) {
      inset = math
          .max(
            0.0,
            (4 * side - frame.size * quietZoneOutside) / (frame.size + 8),
          )
          .ceilToDouble();
      step = (side - 2 * inset) / frame.size;
    }
    final ratio = pixelRatio;
    if (ratio != null) {
      final pixels = (side * ratio).round();
      final margin = (4 * pixels / (frame.size + 8)).ceil();
      inset = margin / ratio;
      step = (pixels - 2 * margin) / (frame.size * ratio);
    }
    double edge(int module) =>
        ((inset + module * step) * ratio!).round() / ratio;
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < frame.size; y++) {
      var x = 0;
      while (x < frame.size) {
        if (!frame.isDark(x, y)) {
          x++;
          continue;
        }
        final start = x;
        do {
          x++;
        } while (x < frame.size && frame.isDark(x, y));
        if (ratio != null) {
          canvas.drawRect(
            Rect.fromLTRB(edge(start), edge(y), edge(x), edge(y + 1)),
            paint,
          );
          continue;
        }
        // Adjacent modules share one horizontal run. Keep no derived matrix or
        // display-list cache beyond the frame's existing mutable owner.
        final left = quietZoneOutside > 0
            ? inset + start * step
            : (start + 4) * step;
        final top = quietZoneOutside > 0 ? inset + y * step : (y + 4) * step;
        // Retain the original last module's right edge, including its rounding.
        final right =
            (quietZoneOutside > 0 ? inset + (x - 1) * step : (x + 3) * step) +
            step;
        canvas.drawRect(Rect.fromLTRB(left, top, right, top + step), paint);
      }
    }
  }

  @override
  bool shouldRepaint(QrMatrixPainter oldDelegate) =>
      oldDelegate.frame != frame ||
      oldDelegate.pixelRatio != pixelRatio ||
      oldDelegate.quietZoneOutside != quietZoneOutside ||
      oldDelegate.background != background;
}
