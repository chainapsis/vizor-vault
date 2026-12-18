part of 'spend_review_details.dart';

/// A transaction-member-level retained-value fact for the read-only details.
class SpendRetainedSummary extends StatelessWidget {
  const SpendRetainedSummary({
    super.key,
    required this.outputs,
    this.primary = false,
  });

  final List<VerifiedValueOutput> outputs;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final retainedZat = outputs
        .where((output) => output.ownership == VerifiedOutputOwnership.retained)
        .fold<int>(0, (sum, output) => sum + output.amountZat);
    if (retainedZat == 0) return const SizedBox.shrink();
    final amount = VaultAmountText(
      retainedZat,
      key: primary ? const ValueKey('review-headline-number') : null,
      textAlign: TextAlign.end,
      style: VaultType.value.copyWith(
        fontSize: 14,
        height: 22 / 14,
        fontWeight: FontWeight.w400,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReviewSheetSummaryRow(
          key: const ValueKey('review-legend-swatch-Back to you'),
          label: ScreenCopy.backToYou,
          divider: false,
          value: primary
              ? KeyedSubtree(
                  key: const ValueKey('review-action-amount'),
                  child: amount,
                )
              : amount,
        ),
      ],
    );
  }
}

class SpendReviewSummary extends StatelessWidget {
  const SpendReviewSummary({
    super.key,
    required this.review,
    required this.outputs,
    required this.accountLabel,
    required this.isPassphraseWallet,
    required this.outputIndexOffset,
    this.showSigningAccount = true,
    this.showFee = true,
    this.showDebit = true,
  });

  final bool showSigningAccount, showFee, showDebit;
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final String accountLabel;
  final bool isPassphraseWallet;
  final int outputIndexOffset;

  @override
  Widget build(BuildContext context) => ReviewCurrency(
    network: review.network,
    child: Builder(builder: _build),
  );
  Widget _build(BuildContext context) {
    final recipients = outputs
        .where(
          (output) =>
              output.ownership == VerifiedOutputOwnership.recipient &&
              output.amountZat > 0,
        )
        .toList(growable: false);
    final retained = outputs
        .where((output) => output.ownership == VerifiedOutputOwnership.retained)
        .toList(growable: false);
    final publicSource =
        review.quantumSafeInputs.isNotEmpty ||
        review.transparentInputs.isNotEmpty ||
        retained.any((output) => output.poolLabel == ScreenCopy.transparent);
    final crossPool = review.movesBetweenPools;

    return Semantics(
      key: const ValueKey('verified-value-flow'),
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showSigningAccount)
            Semantics(
              key: const ValueKey('verified-value-source'),
              identifier: VaultSemanticIds.reviewSource,
              container: true,
              child: ReviewSheetSummaryRow(
                key: const ValueKey('review-route-path'),
                label: ScreenCopy.signingWith,
                flexibleValue: true,
                value: ReviewSigningAccountValue(
                  accountLabel: accountLabel,
                  isPassphraseWallet: isPassphraseWallet,
                ),
              ),
            ),
          if (showSigningAccount)
            _summaryTextRow(
              context,
              ScreenCopy.networkLabel,
              _network(review.network),
            ),
          if (recipients.isNotEmpty)
            _summaryAmountRow(
              context,
              recipients.length == 1
                  ? ScreenCopy.toRecipient
                  : ScreenCopy.toRecipients,
              review.externalPaymentZat,
            ),
          if (showFee)
            _summaryAmountRow(context, ScreenCopy.networkFee, review.feeZat),
          if (showDebit)
            _summaryAmountRow(
              context,
              ScreenCopy.intentTotal,
              review.externalDebitZat,
              strong: true,
              semanticsIdentifier: VaultSemanticIds.reviewTotalDebit,
            ),
          SpendRetainedSummary(
            outputs: outputs,
            primary: review.payments.isEmpty,
          ),
          for (final (index, recipient) in recipients.indexed) ...[
            const SizedBox(height: VaultSpacing.md),
            SpendRecipientSummary(
              output: recipient,
              index: index,
              count: recipients.length,
              semanticIndex: outputIndexOffset + outputs.indexOf(recipient),
              publicSource: publicSource,
              crossPool: crossPool,
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryTextRow(BuildContext context, String label, String value) =>
      ReviewSheetSummaryRow(
        label: label,
        value: Text(
          value,
          textAlign: TextAlign.end,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 16,
            height: 22 / 16,
          ),
        ),
      );

  Widget _summaryAmountRow(
    BuildContext context,
    String label,
    int amount, {
    bool strong = false,
    bool divider = true,
    String? semanticsIdentifier,
  }) {
    final primary =
        label == ScreenCopy.toRecipient ||
        label == ScreenCopy.toRecipients ||
        (label == ScreenCopy.backToYou && review.payments.isEmpty);
    final value = VaultAmountText(
      amount,
      key: primary ? const ValueKey('review-headline-number') : null,
      textAlign: TextAlign.end,
      style: VaultType.value.copyWith(
        fontSize: 14,
        height: 22 / 14,
        fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
      ),
    );
    return ReviewSheetSummaryRow(
      key: ValueKey('review-legend-swatch-$label'),
      label: label,
      strong: strong,
      divider: divider,
      semanticsIdentifier: semanticsIdentifier,
      value: primary
          ? KeyedSubtree(
              key: const ValueKey('review-action-amount'),
              child: value,
            )
          : value,
    );
  }
}

class SpendRecipientSummary extends StatelessWidget {
  const SpendRecipientSummary({
    super.key,
    required this.output,
    required this.index,
    required this.count,
    required this.semanticIndex,
    required this.publicSource,
    required this.crossPool,
  });

  final VerifiedValueOutput output;
  final int index;
  final int count;
  final int semanticIndex;
  final bool publicSource;
  final bool crossPool;

  @override
  Widget build(BuildContext context) {
    final publicRecipient = output.poolLabel == ScreenCopy.transparent;
    final memoText = output.memo?.displayText ?? ScreenCopy.intentNone;
    final (title, body) = publicRecipient
        ? (ScreenCopy.publicRecipient, ScreenCopy.publicRecipientDetail)
        : publicSource
        ? (ScreenCopy.includesPublicFunds, ScreenCopy.transparentAmountsDetail)
        : crossPool
        ? (ScreenCopy.shieldedRecipient, ScreenCopy.crossPoolDisclosure)
        : (ScreenCopy.privatePayment, null);
    final iconColor = publicRecipient
        ? context.warningMark
        : Theme.of(context).brightness == Brightness.dark
        ? VaultColors.dark.accentInk
        : VaultColors.light.accent;
    final heading = count == 1
        ? ScreenCopy.toRecipient
        : ScreenCopy.recipientOf(index + 1, count);

    return Column(
      key: ValueKey('verified-value-output-$index'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          container: true,
          explicitChildNodes: true,
          key: count > 1 ? ValueKey('review-legend-swatch-$heading') : null,
          identifier: VaultSemanticIds.reviewOutputPool(semanticIndex),
          label: output.poolLabel == null
              ? null
              : ScreenCopy.poolSemantics(
                  ScreenCopy.recipientPool,
                  output.poolLabel!,
                ),
          child: Semantics(
            key: ValueKey('verified-value-output-summary-$index'),
            identifier: VaultSemanticIds.reviewOutputSummary(semanticIndex),
            label: ScreenCopy.amountSemantics(
              heading,
              ReviewCurrency.amount(context, output.amountZat),
            ),
            excludeSemantics: true,
            header: true,
            child: Text(
              [heading, ?output.poolLabel].join(' · '),
              style: VaultSheetTokens.groupTitle,
            ),
          ),
        ),
        const SizedBox(height: VaultSpacing.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: VaultIcon(
                publicRecipient ? VaultGlyph.globe : VaultGlyph.shield,
                key: ValueKey('review-route-destination-icon-$index'),
                size: 18,
                color: iconColor,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 16,
                      height: 20 / 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (body != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      body,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontSize: 16, height: 19 / 16),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (output.address case final address?) ...[
          const SizedBox(height: 10),
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewOutputAddress(semanticIndex),
            child: VaultChunkedValue(
              address,
              semanticsLabel: ScreenCopy.fullAddress(address),
              style: VaultType.value.copyWith(fontSize: 14, height: 22 / 14),
            ),
          ),
        ],
        const SizedBox(height: VaultSpacing.xs),
        ReviewSheetSummaryRow(
          label: ScreenCopy.memo,
          divider: false,
          stackedValue: true,
          value: Text(
            memoDirectionalText(memoText),
            semanticsLabel: memoText,
            textAlign: TextAlign.start,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: context.secondaryText,
              fontSize: 16,
              height: 22 / 16,
            ),
          ),
        ),
      ],
    );
  }
}
