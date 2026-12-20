import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/vault_identity.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/theme/theme.dart';

/// Display categories only; native address purposes and policy stay unchanged.
enum ReviewInputAddressKind { shielded, transparent, oneTime, tex, quantumSafe }

class ReviewInputAddressBadge extends StatelessWidget {
  const ReviewInputAddressBadge({super.key, required this.kind});
  final ReviewInputAddressKind kind;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = context.colors;
    final (label, icon, tint) = switch (kind) {
      ReviewInputAddressKind.shielded => (
        ScreenCopy.shieldedAddress,
        VaultGlyph.shield,
        c.ink,
      ),
      ReviewInputAddressKind.transparent => (
        ScreenCopy.transparentAddress,
        VaultGlyph.globe,
        c.warnInk,
      ),
      ReviewInputAddressKind.tex => (
        ScreenCopy.texAddress,
        VaultGlyph.arrowOutward,
        c.warnInk,
      ),
      ReviewInputAddressKind.oneTime => (
        ScreenCopy.oneTimeAddress,
        VaultGlyph.clock,
        scheme.secondary,
      ),
      // Public on chain like transparent, but in primary ink with its pool sign.
      ReviewInputAddressKind.quantumSafe => (
        ScreenCopy.quantumSafeAddress,
        VaultGlyph.poolQuantumSafe,
        c.ink,
      ),
    };
    return ReviewAddressBadge(
      label: label,
      tint: tint,
      icon: VaultIcon(icon, size: 16, color: tint),
    );
  }
}

/// The caller owns address classification and the associated semantics.
class ReviewAddressBadge extends StatelessWidget {
  const ReviewAddressBadge({
    super.key,
    required this.label,
    required this.tint,
    required this.icon,
  });
  final String label;
  final Color tint;
  final Widget icon;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Color.alphaBlend(
        tint.withValues(alpha: 0.06),
        Theme.of(context).colorScheme.surface,
      ),
      borderRadius: BorderRadius.circular(VaultRadii.pill),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: VaultSpacing.xs,
        vertical: VaultSpacing.xxs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: icon),
          const SizedBox(width: VaultSpacing.xxs),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                height: 1.3,
                fontWeight: FontWeight.w500,
                color: tint,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class ReviewSigningAccountValue extends StatelessWidget {
  const ReviewSigningAccountValue({
    super.key,
    required this.accountLabel,
    this.isPassphraseWallet = false,
    this.alignment = WrapAlignment.end,
  });
  final WrapAlignment alignment;
  final String accountLabel;
  final bool isPassphraseWallet;
  @override
  Widget build(BuildContext context) => VaultIdentityValue(
    key: const ValueKey('review-route-source-icon'),
    fallbackName: accountLabel,
    alignEnd: alignment == WrapAlignment.end,
  );
}
