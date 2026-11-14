import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';

import 'design_tokens.dart';

const _ringInset = 2.5;
const _ringRadius = 27.0;
const _cameraGap = 8.0;
const _progressDuration = Duration(milliseconds: 120);

/// A rounded-camera perimeter that fills clockwise from the top centre.
class ScanProgressRing extends StatefulWidget {
  const ScanProgressRing({
    super.key,
    required this.progress,
    required this.child,
    this.strokeWidth = 5,
    this.onProgressComplete,
  });

  final double progress;
  final double strokeWidth;
  final VoidCallback? onProgressComplete;
  final Widget child;

  @override
  State<ScanProgressRing> createState() => _ScanProgressRingState();
}

class _ScanProgressRingState extends State<ScanProgressRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: _progressDuration)
        ..addListener(_repaint)
        ..addStatusListener(_handleAnimationStatus);
  double _from = 0;
  double _target = 0;
  int _targetGeneration = 0;
  bool _completionScheduled = false;
  bool _completionNotified = false;

  double get _value =>
      _from +
      (_target - _from) * Curves.easeOutCubic.transform(_controller.value);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _advanceTo(widget.progress);
  }

  @override
  void didUpdateWidget(covariant ScanProgressRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _advanceTo(widget.progress);
  }

  void _advanceTo(double next) {
    final clamped = next.clamp(0.0, 1.0).toDouble();
    if (clamped < _target) return;
    if (clamped == _target) {
      if (VaultMotion.reduced(context) && _value < _target) {
        _controller.stop();
        _from = _target;
        _controller.value = 1;
      }
      return;
    }
    _targetGeneration++;
    if (VaultMotion.reduced(context)) {
      _controller.stop();
      _from = clamped;
      _target = clamped;
      _controller.value = 1;
      return;
    }
    _from = _value;
    _target = clamped;
    _controller.forward(from: 0);
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _target == 1) {
      _scheduleCompletion();
    }
  }

  void _scheduleCompletion() {
    if (_completionNotified || _completionScheduled) return;
    _completionScheduled = true;
    final generation = _targetGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _completionScheduled = false;
      if (!mounted ||
          generation != _targetGeneration ||
          _target != 1 ||
          _completionNotified) {
        return;
      }
      final callback = widget.onProgressComplete;
      if (callback == null) return;
      _completionNotified = true;
      callback();
    });
  }

  void _repaint() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_target == 1 && _controller.isCompleted) _scheduleCompletion();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      alignment: Alignment.center,
      children: [
        Padding(padding: const EdgeInsets.all(_cameraGap), child: widget.child),
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              key: const ValueKey('shared-scan-progress-ring'),
              painter: ScanProgressPainter(
                progress: _value,
                strokeWidth: widget.strokeWidth,
                trackColor: dark
                    ? AppColors.darkRaised
                    : AppColors.scanTrackLight,
                progressColor: dark
                    ? AppColors.lightGround
                    : AppColors.lightPrimary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class ScanProgressPainter extends CustomPainter {
  const ScanProgressPainter({
    required this.progress,
    required this.strokeWidth,
    required this.trackColor,
    required this.progressColor,
  });

  final double progress;
  final double strokeWidth;
  final Color trackColor;
  final Color progressColor;

  /// Uses an explicit start point so partial paths have deterministic direction.
  Path perimeterPath(Size size) {
    final left = _ringInset;
    final top = _ringInset;
    final right = size.width - _ringInset;
    final bottom = size.height - _ringInset;
    final radius = _ringRadius.clamp(
      0.0,
      (size.shortestSide - _ringInset * 2) / 2,
    );
    final path = Path()..moveTo(size.width / 2, top);
    path
      ..lineTo(right - radius, top)
      ..arcToPoint(Offset(right, top + radius), radius: Radius.circular(radius))
      ..lineTo(right, bottom - radius)
      ..arcToPoint(
        Offset(right - radius, bottom),
        radius: Radius.circular(radius),
      )
      ..lineTo(left + radius, bottom)
      ..arcToPoint(
        Offset(left, bottom - radius),
        radius: Radius.circular(radius),
      )
      ..lineTo(left, top + radius)
      ..arcToPoint(Offset(left + radius, top), radius: Radius.circular(radius))
      ..lineTo(size.width / 2, top);
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final path = perimeterPath(size);
    final track = Paint()
      ..color = trackColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;
    canvas.drawPath(path, track);

    if (progress <= 0) return;
    final metric = path.computeMetrics().single;
    final fill = Paint()
      ..color = progressColor
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawPath(
      metric.extractPath(0, metric.length * progress.clamp(0.0, 1.0)),
      fill,
    );
  }

  @override
  bool shouldRepaint(covariant ScanProgressPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      strokeWidth != oldDelegate.strokeWidth ||
      trackColor != oldDelegate.trackColor ||
      progressColor != oldDelegate.progressColor;
}
