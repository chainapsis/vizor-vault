import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/tokens.dart' show VaultColors;

const _progressDuration = VaultMotion.press;

/// The monotonic camera progress follower with a linear, draft-sized surface.
/// Completion remains post-frame, once per keyed scan, including reduced motion.
class ScanProgressBar extends StatefulWidget {
  const ScanProgressBar({
    super.key,
    required this.progress,
    this.strokeWidth = 6,
    this.width = 128,
    this.onProgressComplete,
  });

  final double progress;
  final double strokeWidth;
  final double width;
  final VoidCallback? onProgressComplete;

  @override
  State<ScanProgressBar> createState() => _ScanProgressBarState();
}

class _ScanProgressBarState extends State<ScanProgressBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _progressDuration,
  )..addStatusListener(_handleAnimationStatus);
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
  void didUpdateWidget(covariant ScanProgressBar oldWidget) {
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

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_target == 1 && _controller.isCompleted) _scheduleCompletion();
    return SizedBox(
      width: widget.width,
      height: widget.strokeWidth,
      child: CustomPaint(
        key: const ValueKey('scan-card-progress'),
        painter: ScanProgressBarPainter(
          progress: _target,
          from: _from,
          animation: _controller,
          strokeWidth: widget.strokeWidth,
          trackColor: VaultColors.cameraTrack,
          progressColor: Colors.white,
        ),
      ),
    );
  }
}

class ScanProgressBarPainter extends CustomPainter {
  const ScanProgressBarPainter({
    required double progress,
    this.from = 0,
    this.animation,
    required this.strokeWidth,
    required this.trackColor,
    required this.progressColor,
  }) : target = progress,
       super(repaint: animation);
  final double from, target, strokeWidth;
  final Animation<double>? animation;
  double get progress => animation == null
      ? target
      : from +
            (target - from) * Curves.easeOutCubic.transform(animation!.value);
  final Color trackColor, progressColor;
  @override
  void paint(Canvas canvas, Size size) {
    final track = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    canvas.drawRRect(track, Paint()..color = trackColor);
    canvas.save();
    canvas.clipRRect(track);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width * progress.clamp(0, 1), size.height),
      Paint()..color = progressColor,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(ScanProgressBarPainter oldDelegate) =>
      target != oldDelegate.target ||
      from != oldDelegate.from ||
      animation != oldDelegate.animation ||
      strokeWidth != oldDelegate.strokeWidth ||
      trackColor != oldDelegate.trackColor ||
      progressColor != oldDelegate.progressColor;
}
