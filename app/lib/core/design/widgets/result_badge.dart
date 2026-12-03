// Adapted from Nikita’s Vault UI: lib/core/widgets/result_badge.dart.
// Source SHA-256: 81a6a79426755f8c13fbfcc50306afea97dcc1e2f9d60e97cc54f0d32af8885b.
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/vault_icons.dart';

enum ResultTone { ok, warn, danger, neutral }

/// Large round mark heading a result screen. Settles in on a soft spring.
class ResultBadge extends StatefulWidget {
  const ResultBadge({super.key, required this.tone, this.size = 72, this.icon});

  final ResultTone tone;
  final double size;
  final IconData? icon;

  @override
  State<ResultBadge> createState() => _ResultBadgeState();
}

class _ResultBadgeState extends State<ResultBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: 0,
  );

  bool? _reduced;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = VaultMotion.reduced(context);
    if (_reduced != reduced) {
      _reduced = reduced;
      _play();
    }
  }

  @override
  void didUpdateWidget(ResultBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tone != widget.tone) _play();
  }

  void _play() {
    if (_reduced ?? false) {
      _controller.value = 1;
      return;
    }
    _controller.value = 0;
    _controller.animateWith(
      SpringSimulation(
        VaultMotion.spring(damping: 0.72, response: 0.42),
        0,
        1,
        0,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (Color bg, Color fg, IconData icon) = switch (widget.tone) {
      ResultTone.ok => (c.okSoft, c.ok, VaultIcons.check),
      ResultTone.warn => (c.warn, c.onWarn, VaultIcons.alert),
      ResultTone.danger => (c.dangerSoft, c.danger, VaultIcons.close),
      ResultTone.neutral => (c.surfaceSunken, c.inkSecondary, VaultIcons.more),
    };
    final reduced = VaultMotion.reduced(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final v = reduced ? 1.0 : _controller.value;
        return Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.scale(scale: 0.7 + 0.3 * v, child: child),
        );
      },
      child: AnimatedContainer(
        duration: reduced ? Duration.zero : VaultMotion.base,
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: Icon(widget.icon ?? icon, size: widget.size * 0.5, color: fg),
      ),
    );
  }
}
