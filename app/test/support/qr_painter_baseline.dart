// Frozen per-module renderer from a1e671dd for pixel-equivalence regression.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';

class BaselineQrMatrixPainter extends CustomPainter {
  BaselineQrMatrixPainter(this.frame, {this.quietZoneOutside = 0});
  final QrFrame frame;

  /// White space already provided outside this painter, in logical pixels.
  final double quietZoneOutside;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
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
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < frame.size; y++) {
      for (var x = 0; x < frame.size; x++) {
        if (frame.isDark(x, y)) {
          canvas.drawRect(
            Rect.fromLTWH(
              quietZoneOutside > 0 ? inset + x * step : (x + 4) * step,
              quietZoneOutside > 0 ? inset + y * step : (y + 4) * step,
              step,
              step,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(BaselineQrMatrixPainter oldDelegate) =>
      oldDelegate.frame != frame ||
      oldDelegate.quietZoneOutside != quietZoneOutside;
}
