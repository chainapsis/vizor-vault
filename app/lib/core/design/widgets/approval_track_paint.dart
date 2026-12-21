part of 'slide_to_approve.dart';

class _ApprovalBarClipper extends CustomClipper<Rect> {
  const _ApprovalBarClipper(this.extent);
  final double extent;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, extent, size.height);

  @override
  bool shouldReclip(_ApprovalBarClipper oldClipper) =>
      extent != oldClipper.extent;
}

/// Paint-only source shimmer; it never drives the approval position.
class _ApprovalShimmer extends StatefulWidget {
  const _ApprovalShimmer({
    required this.baseColor,
    required this.highlightColor,
    required this.stillColor,
    required this.child,
  });
  final Color baseColor, highlightColor, stillColor;
  final Widget child;

  @override
  State<_ApprovalShimmer> createState() => _ApprovalShimmerState();
}

class _ApprovalShimmerState extends State<_ApprovalShimmer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );
  bool _active = true;
  bool _still = true;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void _sync() {
    _still =
        SlideToApprove.debugDisableShimmer ||
        VaultMotion.reduced(context) ||
        !_active ||
        !TickerMode.valuesOf(context).enabled;
    if (_still) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    setState(() {
      _active = state == AppLifecycleState.resumed;
      _sync();
    });
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final sweep = (_controller.value / .85).clamp(0.0, 1.0);
        return ShaderMask(
          key: const ValueKey('slide-to-approve-shimmer'),
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: _still
                ? [widget.stillColor, widget.stillColor, widget.stillColor]
                : [widget.baseColor, widget.highlightColor, widget.baseColor],
            stops: const [.35, .5, .65],
            transform: _ApprovalShimmerGradient(-.68 + 1.36 * sweep),
          ).createShader(bounds),
          child: child,
        );
      },
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }
}

class _ApprovalShimmerGradient extends GradientTransform {
  const _ApprovalShimmerGradient(this.fraction);
  final double fraction;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * fraction, 0, 0);
}

/// Matches the bar's real ink footprint when large text grows the track.
class _ExpandedApprovalBarClipper extends CustomClipper<Path> {
  const _ExpandedApprovalBarClipper(this.width);
  final double width;

  @override
  Path getClip(Size size) => width <= 0
      ? Path()
      : const StadiumBorder().getOuterPath(
          Rect.fromLTWH(0, 0, width, size.height),
        );

  @override
  bool shouldReclip(_ExpandedApprovalBarClipper oldClipper) =>
      oldClipper.width != width;
}
