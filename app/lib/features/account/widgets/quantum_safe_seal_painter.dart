part of 'quantum_safe_seal.dart';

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
