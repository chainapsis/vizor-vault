part of 'shared_scan_layout.dart';

class _ViewfinderConnectionNote extends StatelessWidget {
  const _ViewfinderConnectionNote({required this.label, required this.style});
  final String label;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      key: const ValueKey('scan-connection-warning'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: ShapeDecoration(
        color: Colors.white.withValues(alpha: .14),
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(18)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ExcludeSemantics(
            child: SizedBox.square(
              dimension: 20,
              child: Center(
                child: WarnMark(size: 17, colors: VaultColors.dark),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: style)),
        ],
      ),
    ),
  );
}

class _ScanCardShade extends CustomPainter {
  const _ScanCardShade(this.window);
  final Rect window;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(
        RRect.fromRectAndRadius(window, Radius.circular(window.width * .18)),
      ),
    Paint()..color = Colors.black.withValues(alpha: .7),
  );
  @override
  bool shouldRepaint(_ScanCardShade oldDelegate) =>
      window != oldDelegate.window;
}

/// Viewfinder brackets. A lit flashlight adds a soft glow around them.
class _ScanCorners extends StatelessWidget {
  const _ScanCorners({
    required this.window,
    required this.color,
    required this.torch,
  });
  final Rect window;
  final Color color;
  final QrCameraTorchController? torch;

  @override
  Widget build(BuildContext context) {
    final torch = this.torch;
    if (torch == null) {
      return CustomPaint(painter: _ScanCardCorners(window, color: color));
    }
    return ListenableBuilder(
      listenable: torch,
      builder: (context, _) => TweenAnimationBuilder<double>(
        tween: Tween(end: torch.available && torch.enabled ? 1 : 0),
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.quick,
        curve: VaultMotion.easeOut,
        builder: (context, glow, _) => CustomPaint(
          key: const ValueKey('scan-torch-bracket-glow'),
          painter: _ScanCardCorners(window, color: color, glow: glow),
        ),
      ),
    );
  }
}

class _ScanCardCorners extends CustomPainter {
  const _ScanCardCorners(this.window, {required this.color, this.glow = 0});
  final Rect window;
  final Color color;

  /// Flashlight glow strength from 0 (off) to 1 (lit).
  final double glow;
  static const _stroke = 4.0;
  @override
  void paint(Canvas canvas, Size size) {
    if (glow > 0) {
      _corners(
        canvas,
        Paint()
          ..color = Colors.white.withValues(alpha: .3 * glow)
          ..strokeWidth = 6
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
    _corners(
      canvas,
      Paint()
        ..color = color
        ..strokeWidth = _stroke
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  void _corners(Canvas canvas, Paint p) {
    canvas.save();
    canvas.translate(window.center.dx, window.center.dy);
    for (var i = 0; i < 4; i++) {
      final half = window.width / 2 - _stroke / 2;
      final radius = window.width * .18;
      final arm = window.width * .31;
      canvas.drawPath(
        Path()
          ..moveTo(-half + arm, -half)
          ..lineTo(-half + radius, -half)
          ..arcToPoint(
            Offset(-half, -half + radius),
            radius: Radius.circular(radius),
            clockwise: false,
          )
          ..lineTo(-half, -half + arm),
        p,
      );
      canvas.rotate(math.pi / 2);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScanCardCorners oldDelegate) =>
      window != oldDelegate.window ||
      color != oldDelegate.color ||
      glow != oldDelegate.glow;
}
