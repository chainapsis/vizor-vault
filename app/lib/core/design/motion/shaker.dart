// Adapted from Nikita’s Vault UI: lib/core/widgets/shaker.dart.
// Source SHA-256: f27983d0e8b28827cbb9c426e81ec564b77a3f549233091fff547639e7ac67be.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';

/// Shakes its child sideways — the "no" gesture for a wrong PIN or word.
/// Shake it by bumping [trigger], or call [ShakerState.shake] through a
/// `GlobalKey<ShakerState>` where only one instance can exist at a time.
class Shaker extends StatefulWidget {
  const Shaker({
    super.key,
    required this.child,
    this.distance = 10,
    this.trigger = 0,
  });

  final Widget child;
  final double distance;

  /// Each change shakes once.
  final int trigger;

  @override
  State<Shaker> createState() => ShakerState();
}

class ShakerState extends State<Shaker> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  void shake() {
    if (!mounted || VaultMotion.reduced(context)) return;
    _controller.forward(from: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (VaultMotion.reduced(context)) _controller.reset();
  }

  @override
  void didUpdateWidget(Shaker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger != oldWidget.trigger) shake();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = _controller.value;
        final dx = math.sin(t * math.pi * 6) * widget.distance * (1 - t);
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
    );
  }
}
