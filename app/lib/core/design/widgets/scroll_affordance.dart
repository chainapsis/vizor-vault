import 'package:material_ui/material_ui.dart';

/// Keeps product scrolling gesture-driven without platform-injected bars.
class VaultScrollBehavior extends MaterialScrollBehavior {
  const VaultScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}

class ScrollAffordance extends StatefulWidget {
  const ScrollAffordance({
    super.key,
    this.controller,
    required this.builder,
    this.fadeEnabled = true,
    this.expand = true,
    this.topFadeHeight = 24,
    this.bottomFadeHeight = 32,
    this.fadeColor,
    this.topFadeBelow,
  });

  final ScrollController? controller;
  final Widget Function(ScrollController) builder;
  final bool fadeEnabled;
  final bool expand;
  final double topFadeHeight;
  final double bottomFadeHeight;
  final Color? fadeColor;
  final LayerLink? topFadeBelow;

  @override
  State<ScrollAffordance> createState() => _ScrollAffordanceState();
}

class _ScrollAffordanceState extends State<ScrollAffordance> {
  static const _topFadeRampExtent = 24.0;
  static const _fadeStops = <double>[0, 0.25, 0.5, 0.75, 1];
  static const _smoothstepValues = <double>[0, 0.15625, 0.5, 0.84375, 1];

  final _ownedController = ScrollController();
  final _viewportKey = GlobalKey();
  bool _canScroll = false;
  double _topFadeStrength = 0;
  bool _showBottomFade = false;
  bool _showAnchoredTopFade = false;
  bool _updateQueued = false;

  ScrollController get _controller => widget.controller ?? _ownedController;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_scheduleUpdate);
    FocusManager.instance.addListener(_scheduleUpdate);
    _scheduleUpdate();
  }

  @override
  void didUpdateWidget(covariant ScrollAffordance oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.controller ?? _ownedController;
    if (!identical(previous, _controller)) {
      previous.removeListener(_scheduleUpdate);
      _controller.addListener(_scheduleUpdate);
    }
    _scheduleUpdate();
  }

  @override
  void dispose() {
    _controller.removeListener(_scheduleUpdate);
    FocusManager.instance.removeListener(_scheduleUpdate);
    _ownedController.dispose();
    super.dispose();
  }

  void _scheduleUpdate() {
    if (_updateQueued) return;
    _updateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateQueued = false;
      if (!mounted) return;
      final position = _controller.positions.length == 1
          ? _controller.position
          : null;
      final canScroll =
          widget.fadeEnabled &&
          position != null &&
          position.maxScrollExtent >= _topFadeRampExtent;
      final showBottomFade =
          canScroll && position.extentAfter > 2 && !_obscuresFocus();
      final showAnchoredTopFade =
          widget.fadeEnabled &&
          widget.topFadeBelow != null &&
          position != null &&
          position.maxScrollExtent > position.minScrollExtent &&
          position.extentBefore > 0;
      final rampExtent = widget.topFadeBelow == null
          ? _topFadeRampExtent
          : widget.bottomFadeHeight;
      final topFadeStrength =
          position != null &&
              rampExtent > 0 &&
              (widget.topFadeBelow == null ? canScroll : showAnchoredTopFade)
          ? _smoothstep((position.extentBefore / rampExtent).clamp(0.0, 1.0))
          : 0.0;
      if (canScroll != _canScroll ||
          (topFadeStrength - _topFadeStrength).abs() > 0.001 ||
          showBottomFade != _showBottomFade ||
          showAnchoredTopFade != _showAnchoredTopFade) {
        setState(() {
          _canScroll = canScroll;
          _topFadeStrength = topFadeStrength;
          _showBottomFade = showBottomFade;
          _showAnchoredTopFade = showAnchoredTopFade;
        });
      }
    });
  }

  static double _smoothstep(double value) => value * value * (3 - 2 * value);

  BoxDecoration _fadeDecoration(
    BuildContext context, {
    required bool towardBottom,
    required double strength,
  }) {
    final background =
        widget.fadeColor ?? Theme.of(context).scaffoldBackgroundColor;
    final values = towardBottom
        ? _smoothstepValues
        : _smoothstepValues.reversed;
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: _fadeStops,
        colors: [
          for (final value in values)
            background.withValues(alpha: value * strength),
        ],
      ),
    );
  }

  bool _obscuresFocus() {
    final viewportContext = _viewportKey.currentContext;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (viewportContext == null || focusContext == null) return false;
    var inside = identical(viewportContext, focusContext);
    focusContext.visitAncestorElements((ancestor) {
      if (identical(ancestor, viewportContext)) inside = true;
      return !inside;
    });
    if (!inside) return false;
    final viewport = viewportContext.findRenderObject();
    final focused = focusContext.findRenderObject();
    if (viewport is! RenderBox ||
        focused is! RenderBox ||
        !viewport.hasSize ||
        !focused.hasSize) {
      return false;
    }
    final bottom = viewport.localToGlobal(Offset(0, viewport.size.height)).dy;
    final focusTop = focused.localToGlobal(Offset.zero).dy;
    final focusBottom = focused
        .localToGlobal(Offset(0, focused.size.height))
        .dy;
    return focusTop < bottom && focusBottom > bottom - widget.bottomFadeHeight;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _scheduleUpdate();
          return false;
        },
        child: Stack(
          key: _viewportKey,
          fit: widget.expand ? StackFit.expand : StackFit.loose,
          children: [
            widget.builder(_controller),
            if (widget.topFadeBelow == null && widget.fadeEnabled && _canScroll)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: widget.topFadeHeight,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('scroll-top-fade'),
                    decoration: _fadeDecoration(
                      context,
                      towardBottom: false,
                      strength: _topFadeStrength,
                    ),
                  ),
                ),
              ),
            if (widget.topFadeBelow != null && _showAnchoredTopFade)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: widget.bottomFadeHeight,
                child: CompositedTransformFollower(
                  link: widget.topFadeBelow!,
                  showWhenUnlinked: false,
                  targetAnchor: Alignment.bottomLeft,
                  followerAnchor: Alignment.topLeft,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      key: const ValueKey('scroll-top-fade'),
                      decoration: _fadeDecoration(
                        context,
                        towardBottom: false,
                        strength: _topFadeStrength,
                      ),
                    ),
                  ),
                ),
              ),
            if (widget.fadeEnabled && _showBottomFade)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: widget.bottomFadeHeight,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('scroll-bottom-fade'),
                    decoration: _fadeDecoration(
                      context,
                      towardBottom: true,
                      strength: 1,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
}
