// Adapted from Nikita's Vault UI: lib/core/widgets/reveal.dart.
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';

/// Settles incoming paint below a covering page without retaining old content.
/// Releasing the scope does not replay the settled entrance.
class VaultRevealScope extends InheritedWidget {
  const VaultRevealScope({
    super.key,
    required this.enabled,
    required super.child,
  });
  final bool enabled;
  static bool enabledOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultRevealScope>()?.enabled ??
      true;
  @override
  bool updateShouldNotify(VaultRevealScope oldWidget) =>
      enabled != oldWidget.enabled;
}

/// Staggers visual entry without moving the layout, blocking input or
/// retaining the preceding page.
class Reveal extends StatefulWidget {
  const Reveal({
    super.key,
    required this.child,
    this.index = 0,
    this.duration = VaultMotion.entrance,
    this.offset = 10,
    this.enabled = true,
    this.replayOnReturn = true,
  });

  final Widget child;
  final int index;
  final Duration duration;
  final double offset;
  final bool enabled;

  /// A parent visible beneath an interactive pop has already entered.
  final bool replayOnReturn;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);
  Timer? _delay;
  bool? _reduced;
  bool _onStage = true;
  bool _returning = false;
  bool _allowed = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = VaultMotion.reduced(context);
    final onStage = TickerMode.valuesOf(context).enabled;
    // A page settled while covered must stay settled when uncovered.
    final cameBack = _allowed && onStage && !_onStage && widget.replayOnReturn;
    _allowed = VaultRevealScope.enabledOf(context);
    _onStage = onStage;
    if (!_allowed || (!widget.replayOnReturn && !onStage)) {
      _reduced = reduced;
      _finish();
    } else if (_reduced == null) {
      _reduced = reduced;
      if (widget.enabled) _start();
    } else if (_reduced != reduced) {
      _reduced = reduced;
      _finish();
    } else if (cameBack && widget.enabled) {
      _returning = true;
      _start();
    }
  }

  @override
  void didUpdateWidget(Reveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled == widget.enabled) return;
    if (widget.enabled) {
      _returning = false;
      _start();
    } else {
      _finish();
    }
  }

  void _start() {
    _delay?.cancel();
    if (!_allowed || (!widget.replayOnReturn && !_onStage)) {
      _finish();
      return;
    }
    final reduced = _reduced ?? false;
    _controller
      ..duration = reduced ? VaultMotion.quick : widget.duration
      ..value = 0;
    final delay = reduced ? Duration.zero : VaultMotion.stagger * widget.index;
    if (delay == Duration.zero) {
      unawaited(_controller.forward());
    } else {
      _delay = Timer(delay, () => unawaited(_controller.forward()));
    }
  }

  void _finish() {
    _delay?.cancel();
    _controller.value = 1;
  }

  @override
  void dispose() {
    _delay?.cancel();
    _controller.dispose();
    super.dispose();
  }

  late final _opacity = _controller.drive(
    CurveTween(curve: VaultMotion.easeOut),
  );

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _opacity,
    alwaysIncludeSemantics: true,
    child: AnimatedBuilder(
      animation: _opacity,
      child: widget.child,
      builder: (_, child) {
        final from = _returning ? -widget.offset : widget.offset;
        final dy = (_reduced ?? false) ? 0.0 : (1 - _opacity.value) * from;
        return Transform.translate(offset: Offset(0, dy), child: child);
      },
    ),
  );
}
