import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'copy/model_copy.dart';
import 'design_tokens.dart';
import 'disclosure_row.dart';
import 'haze_components.dart';
import 'passphrase_wallet_badge.dart';
import 'vault_icon.dart';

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
    padding: const EdgeInsets.only(bottom: HazeSpacing.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: HazeSpacing.sm),
        HazeSurface(
          padding: const EdgeInsets.all(HazeSpacing.md),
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
      HazeDisclosureRow(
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
        dark ? AppColors.darkBody : AppColors.lightBody,
      ),
      ReviewInputAddressKind.transparent => (
        ScreenCopy.transparentAddress,
        VaultGlyph.globe,
        dark ? AppColors.warning : AppColors.lightWarning,
      ),
      ReviewInputAddressKind.tex => (
        ScreenCopy.texAddress,
        VaultGlyph.arrowOutward,
        dark ? AppColors.warning : AppColors.lightWarning,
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
        borderRadius: BorderRadius.circular(HazeRadii.pill),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HazeSpacing.xs,
          vertical: HazeSpacing.xxs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(child: VaultIcon(icon, size: 16, color: tint)),
            const SizedBox(width: HazeSpacing.xxs),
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HazeFactRow(
        label: ScreenCopy.signingWith,
        valueChild: ReviewSigningAccountValue(
          accountLabel: accountLabel,
          isPassphraseWallet: isPassphraseWallet,
        ),
      ),
      HazeFactRow(label: ScreenCopy.networkLabel, value: networkLabel),
    ],
  );
}

class ReviewSigningAccountValue extends StatelessWidget {
  const ReviewSigningAccountValue({
    super.key,
    required this.accountLabel,
    this.isPassphraseWallet = false,
  });
  final String accountLabel;
  final bool isPassphraseWallet;
  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: HazeSpacing.xs,
    runSpacing: HazeSpacing.xxs,
    children: [
      Text(
        isPassphraseWallet ? ModelCopy.account0 : accountLabel,
        textAlign: TextAlign.end,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: 15,
          height: 22 / 15,
        ),
      ),
      if (isPassphraseWallet) const PassphraseWalletBadge(),
    ],
  );
}
