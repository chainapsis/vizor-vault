import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';

/// The ordinary Home is never part of either animated layer. Native camera
/// and QR surfaces are removed before their card exits.
class ScanCardTransition extends StatefulWidget {
  const ScanCardTransition({
    super.key,
    required this.backdrop,
    required this.card,
    this.animate = true,
    this.animateEntry = true,
  });

  final Widget backdrop;
  final Widget Function(BuildContext context, bool cameraReady) card;
  final bool animate;
  final bool animateEntry;

  @override
  State<ScanCardTransition> createState() => ScanCardTransitionState();
}

class ScanCardTransitionState extends State<ScanCardTransition>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _card = AnimationController(
    vsync: this,
    duration: VaultMotion.page,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.animate && widget.animateEntry ? 0 : 1,
  );
  late final _scrim = AnimationController(
    vsync: this,
    duration: VaultMotion.page,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.animate && widget.animateEntry ? 0 : 1,
  );
  bool _closing = false;
  bool _cameraEntered = false;
  bool _active = true;
  bool _reduced = false;
  Future<void>? _exit;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    if (widget.animate && widget.animateEntry) {
      _card.animateTo(1, curve: VaultMotion.enter);
      _scrim.animateTo(1, curve: VaultMotion.enter);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = VaultMotion.reduced(context);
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
    _card.stop(canceled: true);
    _scrim.stop(canceled: true);
    _card.value = 0;
    _scrim.value = 0;
  }

  Future<void> _close() async {
    if (!mounted || !_active || !widget.animate) return;
    setState(() => _closing = true);
    try {
      await _card.animateBack(0, curve: VaultMotion.exit).orCancel;
      await _scrim.animateBack(0, curve: VaultMotion.exit).orCancel;
    } on TickerCanceled {
      // Lifecycle retirement/disposal must never hold navigation or cleanup.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _active = state == AppLifecycleState.resumed;
      if (!_active) {
        _card.stop(canceled: true);
        _scrim.stop(canceled: true);
      } else if (!_closing) {
        if (!_card.isCompleted) _card.animateTo(1, curve: VaultMotion.enter);
        if (!_scrim.isCompleted) _scrim.animateTo(1, curve: VaultMotion.enter);
      }
    });
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) setState(() => _reduced = VaultMotion.reduced(context));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _card.dispose();
    _scrim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(
        key: const ValueKey('scan-home-backdrop'),
        child: widget.backdrop,
      ),
      FadeTransition(
        key: const ValueKey('scan-card-scrim'),
        opacity: _scrim,
        child: const ColoredBox(color: Color(0x33141818)),
      ),
      AnimatedBuilder(
        animation: _card,
        builder: (context, _) {
          _cameraEntered |=
              _active && !_closing && _card.value == _card.upperBound;
          return FadeTransition(
            key: const ValueKey('scan-card-opacity'),
            opacity: _card,
            alwaysIncludeSemantics: true,
            child: Transform.translate(
              key: const ValueKey('scan-card-translation'),
              offset: Offset(0, _reduced ? 0 : 16 * (1 - _card.value)),
              child: widget.card(context, _cameraEntered && !_closing),
            ),
          );
        },
      ),
    ],
  );
}
