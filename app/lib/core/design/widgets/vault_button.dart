// Adapted from Nikita’s Vault UI: lib/core/widgets/vault_button.dart.
import 'package:flutter/widgets.dart';

import '../haptics.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import 'pressable.dart';
import '../motion/swap.dart';

enum VaultButtonKind { primary, secondary, plain }

/// Capsule button. Primary is the one action a screen is asking for;
/// plain is the quiet alternative beneath it.
class VaultButton extends StatelessWidget {
  const VaultButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.identifier,
    this.kind = VaultButtonKind.primary,
    this.icon,
    this.expand = true,
    this.glow = false,
    this.busy = false,
  });

  const VaultButton.secondary({
    super.key,
    required this.label,
    required this.onPressed,
    this.identifier,
    this.icon,
    this.expand = true,
    this.busy = false,
  }) : kind = VaultButtonKind.secondary,
       glow = false;

  const VaultButton.plain({
    super.key,
    required this.label,
    required this.onPressed,
    this.identifier,
    this.icon,
    this.expand = true,
    this.busy = false,
  }) : kind = VaultButtonKind.plain,
       glow = false;

  final String label;
  final String? identifier;
  final VoidCallback? onPressed;
  final VaultButtonKind kind;
  final Widget? icon;
  final bool expand;
  final bool glow;

  /// Block activation without changing the action's resting paint.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final enabled = onPressed != null;

    final (Color bg, Color fg) = switch (kind) {
      VaultButtonKind.primary => (c.primary, c.onPrimary),
      VaultButtonKind.secondary => (c.surfaceSunken, c.ink),
      VaultButtonKind.plain => (const Color(0x00000000), c.ink),
    };

    return Pressable(
      identifier: identifier,
      semanticLabel: label,
      onPressed: enabled && !busy
          ? () {
              if (kind == VaultButtonKind.primary) Haptics.tap();
              onPressed!();
            }
          : null,
      builder: (context, pressed) {
        final pressedFill = switch (kind) {
          VaultButtonKind.primary => c.primaryPressed,
          VaultButtonKind.secondary => c.surfacePressed,
          VaultButtonKind.plain => c.surfaceSunken,
        };
        final pressedLabel = kind == VaultButtonKind.primary
            ? c.onPrimaryPressed
            : fg;
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: pressed ? 1 : 0),
          duration: VaultMotion.press,
          curve: VaultMotion.easeOut,
          builder: (context, progress, _) {
            final fill = Color.lerp(bg, pressedFill, progress)!;
            final labelColor = Color.lerp(fg, pressedLabel, progress)!;
            return Container(
              constraints: const BoxConstraints(minHeight: 54),
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
              width: expand ? double.infinity : null,
              alignment: expand ? Alignment.center : null,
              decoration: ShapeDecoration(
                color: enabled ? fill : c.surfaceSunken,
                shape: const StadiumBorder(),
                shadows: glow && enabled
                    ? [
                        BoxShadow(
                          color: fill.withValues(alpha: .20),
                          blurRadius: 36,
                        ),
                        BoxShadow(
                          color: fill.withValues(alpha: .14),
                          blurRadius: 12,
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    IconTheme.merge(
                      data: IconThemeData(
                        color: enabled ? labelColor : c.inkSecondary,
                        size: 20,
                      ),
                      child: icon!,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    // A changing label swaps: the old one goes, then the new
                    // one comes. The two are never drawn over each other.
                    child: Swap(
                      child: Text(
                        label,
                        key: ValueKey(label),
                        textAlign: TextAlign.center,
                        style: t.headline.copyWith(
                          color: enabled ? labelColor : c.inkSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
