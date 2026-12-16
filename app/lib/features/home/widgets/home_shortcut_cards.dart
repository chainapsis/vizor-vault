import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/pressable.dart';

/// A shortcut card: symbol top-right, label bottom-left.
class HomeShortcutCard extends StatelessWidget {
  const HomeShortcutCard({
    super.key,
    required this.icon,
    required this.label,
    this.identifier,
    required this.width,
    this.onPressed,
  });

  final IconData icon;
  final double width;
  final String label;
  final String? identifier;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final text = TextPainter(
      text: TextSpan(
        text: label.replaceAll('Vizor Wallet', 'Vizor\u00A0Wallet'),
        style: t.body.copyWith(fontWeight: FontWeight.w500),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: math.max(1, width - 32));
    final height = math.max(134.0, 14 + 24 + 12 + text.height + 17);
    text.dispose();
    return Opacity(
      opacity: onPressed == null ? .4 : 1,
      child: Pressable(
        identifier: identifier,
        semanticLabel: label,
        onPressed: onPressed,
        builder: (context, pressed) => AnimatedContainer(
          duration: VaultMotion.press,
          curve: VaultMotion.easeOut,
          height: height,
          decoration: ShapeDecoration(
            color: c.isDark
                ? (pressed ? c.surfacePressed : c.surface)
                : (pressed ? c.canvas : c.surface),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            shadows: c.isDark ? null : VaultShadows.surface,
          ),
          child: Stack(
            children: [
              Positioned(
                top: 14,
                right: 14,
                child: Icon(icon, size: 24, color: c.ink),
              ),
              Positioned(
                left: 16,
                // Held inside the card, so a longer label wraps to a second
                // line and never runs off its edge.
                right: 16,
                bottom: 17,
                child: BalancedText(
                  label,
                  style: t.body.copyWith(
                    color: c.ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The status surface uses directional placement and a minimum height.
class HomeStatusShortcutCard extends StatelessWidget {
  const HomeStatusShortcutCard({
    super.key,
    required this.icon,
    required this.label,
    required this.identifier,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String identifier;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null;
    final foreground = c.ink;
    return Opacity(
      opacity: enabled ? 1 : .4,
      child: Pressable(
        identifier: identifier,
        semanticLabel: label,
        onPressed: onPressed,
        builder: (context, pressed) => AnimatedContainer(
          duration: VaultMotion.press,
          curve: VaultMotion.easeOut,
          constraints: const BoxConstraints(minHeight: 134),
          decoration: ShapeDecoration(
            color: pressed ? c.surfacePressed : c.surface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            shadows: VaultShadows.raised(c),
          ),
          child: Stack(
            children: [
              Align(
                heightFactor: 1,
                alignment: AlignmentDirectional.bottomStart,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 58, 16, 17),
                  child: Text(
                    label,
                    style: context.type.body.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
              PositionedDirectional(
                top: 14,
                end: 14,
                child: Icon(icon, size: 24, color: foreground),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
