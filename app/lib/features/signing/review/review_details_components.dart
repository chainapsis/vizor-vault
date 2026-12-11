import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../wallet/widgets/passphrase_wallet_badge.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/theme/tokens.dart';

/// A group inside the existing details sheet, never another review step.
class ReviewDetailsSection extends StatelessWidget {
  const ReviewDetailsSection({
    super.key,
    required this.title,
    required this.children,
  });
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: VaultSpacing.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: VaultSpacing.sm),
        VaultSurface(
          padding: const EdgeInsets.all(VaultSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    ),
  );
}

class ReviewTechnicalDetails extends StatelessWidget {
  const ReviewTechnicalDetails({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ReviewDetailsSection(
    title: ScreenCopy.technicalDetails,
    children: [
      VaultDisclosureRow(
        key: const ValueKey('review-technical-details'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: const Text(ScreenCopy.hashesAndMemoBytes),
        children: children,
      ),
    ],
  );
}

/// Display categories only; native address purposes and policy stay unchanged.
enum ReviewInputAddressKind { shielded, transparent, oneTime, tex }

class ReviewInputAddressBadge extends StatelessWidget {
  const ReviewInputAddressBadge({super.key, required this.kind});
  final ReviewInputAddressKind kind;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final (label, icon, tint) = switch (kind) {
      ReviewInputAddressKind.shielded => (
        ScreenCopy.shieldedAddress,
        VaultGlyph.shield,
        dark ? VaultColors.dark.ink : VaultColors.light.ink,
      ),
      ReviewInputAddressKind.transparent => (
        ScreenCopy.transparentAddress,
        VaultGlyph.globe,
        dark ? VaultColors.dark.warnInk : VaultColors.light.warnInk,
      ),
      ReviewInputAddressKind.tex => (
        ScreenCopy.texAddress,
        VaultGlyph.arrowOutward,
        dark ? VaultColors.dark.warnInk : VaultColors.light.warnInk,
      ),
      ReviewInputAddressKind.oneTime => (
        ScreenCopy.oneTimeAddress,
        VaultGlyph.clock,
        scheme.secondary,
      ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(tint.withValues(alpha: 0.06), scheme.surface),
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
            ExcludeSemantics(child: VaultIcon(icon, size: 16, color: tint)),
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
}

/// Public signing context, separated from its transaction network.
class ReviewSigningAccountFacts extends StatelessWidget {
  const ReviewSigningAccountFacts({
    super.key,
    required this.accountLabel,
    required this.networkLabel,
    this.isPassphraseWallet = false,
  });
  final String accountLabel, networkLabel;
  final bool isPassphraseWallet;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final stacked = VaultFactRow.stacks(context, bounds.maxWidth);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VaultFactRow(
            label: ScreenCopy.signingWith,
            valueChild: Align(
              alignment: stacked ? Alignment.centerLeft : Alignment.centerRight,
              child: ReviewSigningAccountValue(
                accountLabel: isPassphraseWallet
                    ? ModelCopy.account0
                    : accountLabel,
                isPassphraseWallet: isPassphraseWallet,
                alignment: stacked ? WrapAlignment.start : WrapAlignment.end,
              ),
            ),
          ),
          VaultFactRow(label: ScreenCopy.networkLabel, value: networkLabel),
        ],
      );
    },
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
  Widget build(BuildContext context) => Wrap(
    alignment: alignment,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: VaultSpacing.xs,
    runSpacing: VaultSpacing.xxs,
    children: [
      Text(
        key: const ValueKey('review-route-source-icon'),
        accountLabel,
        textAlign: alignment == WrapAlignment.end
            ? TextAlign.end
            : TextAlign.start,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: 16,
          height: 22 / 16,
        ),
      ),
      if (isPassphraseWallet) const PassphraseWalletBadge(),
    ],
  );
}

class ReviewSheetSection extends StatelessWidget {
  const ReviewSheetSection({
    super.key,
    required this.title,
    required this.children,
    this.grouped = false,
  });

  final String title;
  final List<Widget> children;
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final rows = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            top: 16,
            bottom: grouped ? 8 : 2,
            left: grouped ? 4 : 0,
          ),
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: VaultSheetTokens.groupTitle.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
                letterSpacing: .2,
              ),
            ),
          ),
        ),
        if (grouped)
          DecoratedBox(
            decoration: BoxDecoration(
              color: context.colors.surface,
              borderRadius: BorderRadius.circular(VaultRadii.surface),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: rows,
            ),
          )
        else
          rows,
      ],
    );
  }
}

class ReviewSheetSummaryRow extends StatelessWidget {
  const ReviewSheetSummaryRow({
    super.key,
    required this.label,
    required this.value,
    this.strong = false,
    this.divider = true,
    this.flexibleValue = false,
    this.stackedValue = false,
    this.semanticsIdentifier,
  });

  final String label;
  final Widget value;
  final bool strong;
  final bool divider;
  final bool flexibleValue;
  final bool stackedValue;
  final String? semanticsIdentifier;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final labelWidget = Text(
        label,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: strong
              ? Theme.of(context).colorScheme.onSurface
              : context.secondaryText,
          fontSize: 16,
          height: 22 / 16,
          fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
        ),
      );
      final stacked =
          stackedValue || VaultFactRow.stacks(context, bounds.maxWidth);
      final account = value;
      final alignedValue = account is ReviewSigningAccountValue
          ? ReviewSigningAccountValue(
              accountLabel: account.accountLabel,
              isPassphraseWallet: account.isPassphraseWallet,
              alignment: stacked ? WrapAlignment.start : WrapAlignment.end,
            )
          : value;
      return VaultIdentifiedSemantics(
        identifier: semanticsIdentifier,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          decoration: divider
              ? BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: Theme.of(context).dividerColor),
                  ),
                )
              : null,
          child: stacked
              ? Column(
                  key: label == ScreenCopy.signingWith
                      ? const ValueKey('review-route-stacked')
                      : null,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    labelWidget,
                    const SizedBox(height: VaultSpacing.xxs),
                    alignedValue,
                  ],
                )
              : Row(
                  key: label == ScreenCopy.signingWith
                      ? const ValueKey('review-route-horizontal')
                      : null,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: labelWidget),
                    const SizedBox(width: VaultSpacing.sm),
                    if (flexibleValue)
                      Flexible(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: alignedValue,
                        ),
                      )
                    else
                      alignedValue,
                  ],
                ),
        ),
      );
    },
  );
}
