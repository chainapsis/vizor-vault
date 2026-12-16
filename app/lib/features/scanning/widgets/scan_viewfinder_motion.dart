part of 'shared_scan_layout.dart';

/// Public viewfinder decoration only. Real scan progress drives reading;
/// this clock never admits capture, advances verification or closes an owner.
class _RequestViewfinderMotion extends StatefulWidget {
  const _RequestViewfinderMotion({
    required this.enabled,
    required this.reading,
    required this.builder,
  });

  final bool enabled, reading;
  final Widget Function(_RequestViewfinderMotionState motion) builder;

  @override
  State<_RequestViewfinderMotion> createState() =>
      _RequestViewfinderMotionState();
}

class _RequestViewfinderMotionState extends State<_RequestViewfinderMotion>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _entranceDuration = Duration(milliseconds: 800);
  static const _brackets = Interval(.1, .72, curve: VaultMotion.easeOut);
  late final _entry = AnimationController(
    vsync: this,
    duration: _entranceDuration,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.enabled ? 0 : 1,
  )..addStatusListener(_entryStatus);
  late final _breathe = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
    animationBehavior: AnimationBehavior.preserve,
  );
  late final _lock = AnimationController(
    vsync: this,
    duration: VaultMotion.base,
    animationBehavior: AnimationBehavior.preserve,
  );
  bool _active = true, _ticking = true, _still = false, _breathing = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = VaultMotion.reduced(context);
    _ticking = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didUpdateWidget(covariant _RequestViewfinderMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled ||
        widget.reading != oldWidget.reading) {
      _sync();
    }
  }

  void _stop() {
    _entry.stop();
    _breathe.stop();
    _lock.stop();
    _breathing = false;
  }

  void _sync() {
    if (!widget.enabled) {
      _stop();
      _entry.value = 1;
      return;
    }
    if (!_active || !_ticking) {
      _stop();
      return;
    }
    if (!_entry.isCompleted && !_entry.isAnimating) _entry.forward();
    if (_still) {
      _breathe.stop();
      _breathe.value = 0;
      _lock.stop();
      _lock.value = widget.reading ? 1 : 0;
      _breathing = false;
    } else if (widget.reading) {
      if (_breathing) {
        _breathe.stop();
        _breathing = false;
      }
      if (_breathe.value > 0 && !_breathe.isAnimating) {
        _breathe.animateBack(
          0,
          duration: VaultMotion.base,
          curve: VaultMotion.easeOut,
        );
      }
      if (!_lock.isCompleted && !_lock.isAnimating) _lock.forward();
    } else {
      _lock.stop();
      _lock.value = 0;
      if (_entry.isCompleted && !_breathing) {
        _breathing = true;
        _breathe.repeat(reverse: true);
      }
    }
  }

  void _entryStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted) return;
    setState(() {
      _still = VaultMotion.reduced(context);
      _sync();
    });
  }

  Widget brackets(Widget child) => !widget.enabled
      ? child
      : RepaintBoundary(
          child: AnimatedBuilder(
            animation: Listenable.merge([_entry, _breathe, _lock]),
            child: child,
            builder: (context, child) {
              final entry = _brackets.transform(_entry.value);
              final settle = _still ? 1.0 : 1 + .15 * (1 - entry);
              final pulse = _still
                  ? 1.0
                  : 1 + .02 * Curves.easeInOut.transform(_breathe.value);
              final closeIn = _still
                  ? 1.0
                  : 1 - .05 * VaultMotion.easeOut.transform(_lock.value);
              return Opacity(
                key: const ValueKey('scan-viewfinder-bracket-opacity'),
                opacity: entry,
                child: Transform.scale(
                  key: const ValueKey('scan-viewfinder-bracket-scale'),
                  scale: settle * pulse * closeIn,
                  child: child,
                ),
              );
            },
          ),
        );

  Widget prompt(Widget child) => _fade(child, delay: 260, length: 380, rise: 6);

  Widget footer(Widget child) =>
      _fade(child, delay: 320, length: 400, rise: 12);

  Widget _fade(
    Widget child, {
    required int delay,
    required int length,
    required double rise,
  }) => !widget.enabled
      ? child
      : AnimatedBuilder(
          animation: _entry,
          child: child,
          builder: (context, child) {
            final progress = Interval(
              delay / 800,
              (delay + length) / 800,
              curve: VaultMotion.easeOut,
            ).transform(_entry.value);
            return Opacity(
              opacity: progress,
              alwaysIncludeSemantics: true,
              child: Transform.translate(
                offset: Offset(0, _still ? 0 : rise * (1 - progress)),
                child: child,
              ),
            );
          },
        );

  @override
  Widget build(BuildContext context) => widget.builder(this);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _entry.dispose();
    _breathe.dispose();
    _lock.dispose();
    super.dispose();
  }
}
