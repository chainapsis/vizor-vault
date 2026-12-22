import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../theme/tokens.dart' show VaultColors;

/// The ordinary Home is never part of either animated layer. Native camera
/// and QR surfaces are removed before their card exits.
class ScanCardTransition extends StatefulWidget {
  const ScanCardTransition({
    super.key,
    required this.backdrop,
    this.entryBackdrop,
    required this.card,
    this.animate = true,
    this.animateEntry = true,
  });

  final Widget backdrop;
  final Widget? entryBackdrop;
  final Widget Function(BuildContext context, bool cameraReady) card;
  final bool animate;
  final bool animateEntry;

  @override
  State<ScanCardTransition> createState() => ScanCardTransitionState();
}

class ScanCardTransitionState extends State<ScanCardTransition>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _controller = AnimationController(
    vsync: this,
    duration: VaultMotion.page,
    reverseDuration: VaultMotion.disclosure,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.animate && widget.animateEntry ? 0 : 1,
  );
  late final _opacity = CurvedAnimation(
    parent: _controller,
    curve: VaultMotion.easeInOut,
    reverseCurve: Curves.easeOut,
  );
  bool _closing = false;
  bool _cameraEntered = false;
  bool _active = true;
  Future<void>? _exit;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_admitWhenOpaque);
  }

  bool _started = false;
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = VaultMotion.reduced(context);
    if (_reduced) {
      _controller.value = _closing ? 0 : 1;
    } else if (!_started && _active && !_closing && !_controller.isCompleted) {
      _controller.forward();
    }
    _started = true;
    _admitWhenOpaque();
  }

  void _admitWhenOpaque() {
    if (_active && !_closing && !_cameraEntered && _controller.value == 1) {
      setState(() => _cameraEntered = true);
    }
  }

  /// Called after native close/hidden ACK and owner drain, before returning to
  /// Home. Neither camera retirement nor native work waits for this animation.
  Future<void> close() => _exit ??= _close().timeout(
    VaultMotion.scanCardExit,
    onTimeout: _finishExit,
  );

  void _finishExit() {
    if (!mounted) return;
    // A muted TickerMode need not cancel its ticker. End the presentation even
    // then, without keeping either layer or an abandoned animation alive.
    _controller.stop(canceled: true);
    _controller.value = 0;
  }

  Future<void> _close() async {
    if (!mounted || !_active || !widget.animate) return;
    setState(() => _closing = true);
    if (_reduced) {
      _finishExit();
      return;
    }
    try {
      await _controller.reverse().orCancel;
    } on TickerCanceled {
      // Lifecycle retirement/disposal must never hold navigation or cleanup.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _active = state == AppLifecycleState.resumed;
      if (!_active) {
        _controller.stop(canceled: true);
      } else if (!_closing) {
        if (!_controller.isCompleted) _controller.forward();
        _admitWhenOpaque();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(
        key: const ValueKey('scan-home-backdrop'),
        child: _cameraEntered || _closing
            ? widget.backdrop
            : widget.entryBackdrop ?? widget.backdrop,
      ),
      FadeTransition(
        key: const ValueKey('scan-card-scrim'),
        opacity: _opacity,
        child: const ColoredBox(color: VaultColors.scanBackdrop),
      ),
      FadeTransition(
        key: const ValueKey('scan-card-opacity'),
        opacity: _opacity,
        alwaysIncludeSemantics: true,
        child: widget.card(context, _cameraEntered && !_closing),
      ),
    ],
  );
}
