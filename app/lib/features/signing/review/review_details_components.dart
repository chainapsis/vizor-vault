import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/vault_identity.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/theme/theme.dart';
import 'review_presentation.dart' show memoDirectionalText;

/// Display categories only; native address purposes and policy stay unchanged.
enum ReviewInputAddressKind { shielded, transparent, oneTime, tex, postQuantum }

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
        VaultGlyph.poolTransparent,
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
      // Public on chain like every transparent address, and marked the same.
      ReviewInputAddressKind.postQuantum => (
        ScreenCopy.postQuantumAddressKind,
        VaultGlyph.poolTransparent,
        c.warnInk,
      ),
    };
    return ReviewAddressBadge(
      label: label,
      tint: tint,
      icon: VaultIcon(icon, size: 16, color: tint),
    );
  }
}

/// A memo's own words. They are always quoted, and named as memo text for
/// assistive technology, so a memo that says "None" cannot pass for no memo.
class ReviewMemoText extends StatelessWidget {
  const ReviewMemoText(
    this.memo, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
  });
  final String memo;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  static String visible(String memo) =>
      ScreenCopy.quotedMemo(memoDirectionalText(memo));

  @override
  Widget build(BuildContext context) => Text(
    visible(memo),
    semanticsLabel: ScreenCopy.memoTextSemantics(memo),
    textDirection: TextDirection.ltr,
    style: style,
    textAlign: textAlign,
    maxLines: maxLines,
    overflow: overflow,
  );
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
      borderRadius: BorderRadius.circular(VaultRadius.pill),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: VaultSpace.xs,
        vertical: VaultSpace.xxs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: icon),
          const SizedBox(width: VaultSpace.xxs),
          Flexible(
            child: Text(label, style: VaultType.badge.copyWith(color: tint)),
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
