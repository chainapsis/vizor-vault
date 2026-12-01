// Adapted from Nikita’s Vault UI: lib/core/widgets/dashed_outline.dart.
// Source SHA-256: 44838400b21f9c99721a6485990fd65ac6b1e2d191a0572566614d7c07ba129a.
import 'package:flutter/widgets.dart';

/// Paints a dashed rounded outline around its box.
class DashedOutlinePainter extends CustomPainter {
  DashedOutlinePainter({
    required this.color,
    required this.radius,
    this.dash = 5,
    this.gap = 4,
    this.strokeWidth = 1,
  });

  final Color color;
  final double radius;
  final double dash;
  final double gap;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      // Round ends once the line has some weight; dash and gap are measured
      // between centres, so the caps eat into the gap.
      ..strokeCap = strokeWidth > 1 ? StrokeCap.round : StrokeCap.butt;
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += dash + gap) {
        canvas.drawPath(metric.extractPath(d, d + dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(DashedOutlinePainter old) =>
      old.color != color ||
      old.radius != radius ||
      old.dash != dash ||
      old.gap != gap ||
      old.strokeWidth != strokeWidth;
}
