// Adapted from Nikita’s Vault UI: lib/core/widgets/result_badge.dart.
// Source SHA-256: 81a6a79426755f8c13fbfcc50306afea97dcc1e2f9d60e97cc54f0d32af8885b.
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/vault_icons.dart';

enum ResultTone { ok, warn, danger, neutral }

/// A static result disc and glyph.
class ResultBadge extends StatelessWidget {
  const ResultBadge({
    super.key,
    required this.tone,
    this.size = 72,
    this.icon,
    this.glyphDelay,
  });

  final ResultTone tone;
  final double size;
  final IconData? icon;

  /// Retained for call-site compatibility; the badge renders statically.
  final Duration? glyphDelay;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (Color bg, Color fg, IconData fallbackIcon) = switch (tone) {
      ResultTone.ok => (c.okSoft, c.ok, VaultIcons.check),
      ResultTone.warn => (c.warn, c.onWarn, VaultIcons.alert),
      ResultTone.danger => (c.dangerSoft, c.danger, VaultIcons.close),
      ResultTone.neutral => (c.surfaceSunken, c.inkSecondary, VaultIcons.more),
    };
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: Center(
          child: Icon(icon ?? fallbackIcon, size: size * .5, color: fg),
        ),
      ),
    );
  }
}
