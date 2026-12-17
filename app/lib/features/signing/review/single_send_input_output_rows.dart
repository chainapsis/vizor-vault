part of 'spend_review_details.dart';

class _SingleSendInputRow extends StatelessWidget {
  const _SingleSendInputRow({
    required this.ordinal,
    required this.amount,
    required this.kind,
    required this.divider,
  });

  final int ordinal;
  final int amount;
  final ReviewInputAddressKind kind;
  final bool divider;

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('review-input-$ordinal'),
    constraints: const BoxConstraints(minHeight: 48),
    padding: const EdgeInsets.symmetric(vertical: 12),
    decoration: divider
        ? BoxDecoration(
            border: Border(
              bottom: BorderSide(color: Theme.of(context).dividerColor),
            ),
          )
        : null,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SingleSendRow(
          label: ScreenCopy.inputOrdinal(ordinal),
          divider: false,
          minHeight: 0,
          value: VaultAmountText(
            amount,
            textAlign: TextAlign.end,
            style: VaultType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
        const SizedBox(height: 6),
        ReviewInputAddressBadge(kind: kind),
      ],
    ),
  );
}

class _SingleSendOutputRow extends StatelessWidget {
  const _SingleSendOutputRow({
    required this.output,
    required this.title,
    required this.index,
    required this.semanticIndex,
    required this.divider,
    this.retainedLegendLabel,
  });

  final VerifiedValueOutput output;
  final String title;
  final int index;
  final int semanticIndex;
  final bool divider;
  final String? retainedLegendLabel;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 48),
    padding: const EdgeInsets.symmetric(vertical: 12),
    decoration: divider
        ? BoxDecoration(
            border: Border(
              bottom: BorderSide(color: Theme.of(context).dividerColor),
            ),
          )
        : null,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SingleSendRow(
          key: ValueKey('verified-value-output-detail-$index'),
          label: title,
          divider: false,
          minHeight: 0,
          value: VaultAmountText(
            output.amountZat,
            key: retainedLegendLabel == null
                ? null
                : ValueKey('review-legend-swatch-$retainedLegendLabel'),
            textAlign: TextAlign.end,
            style: VaultType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
        if (output.ownership == VerifiedOutputOwnership.recipient &&
            output.addressKind != null) ...[
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ReviewInputAddressBadge(
              kind: switch (output.addressKind!) {
                SpendAddressKind.unified ||
                SpendAddressKind.sapling => ReviewInputAddressKind.shielded,
                SpendAddressKind.transparent =>
                  ReviewInputAddressKind.transparent,
                SpendAddressKind.tex => ReviewInputAddressKind.tex,
                SpendAddressKind.quantumSafe =>
                  ReviewInputAddressKind.quantumSafe,
              },
            ),
          ),
        ],
        if (output.poolLabel case final pool?) ...[
          const SizedBox(height: 2),
          Semantics(
            label: ScreenCopy.poolSemantics(
              output.isMoveTarget
                  ? ScreenCopy.destinationPool
                  : output.ownership == VerifiedOutputOwnership.retained
                  ? ScreenCopy.changePool
                  : ScreenCopy.recipientPool,
              pool,
            ),
            excludeSemantics: true,
            child: Text(
              pool,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: context.secondaryText,
                fontSize: 16,
                height: 19 / 16,
              ),
            ),
          ),
        ],
        if (output.role != SpendOutputRole.ownedInternal &&
            output.ownershipNote != null)
          Text(
            output.ownershipNote!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: context.secondaryText,
              fontSize: 16,
              height: 19 / 16,
            ),
          ),
        if (output.address case final address?
            when output.ownership == VerifiedOutputOwnership.retained ||
                output.amountZat == 0) ...[
          const SizedBox(height: 6),
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewOutputAddress(semanticIndex),
            child: VaultChunkedValue(
              address,
              key: ValueKey('verified-value-output-address-$index'),
              semanticsLabel: ScreenCopy.fullAddress(address),
              style: VaultType.value.copyWith(fontSize: 14, height: 22 / 14),
            ),
          ),
        ],
        if (output.memo case final memo? when output.amountZat == 0) ...[
          const SizedBox(height: VaultSpacing.xs),
          ReviewSheetSummaryRow(
            key: ValueKey('zero-value-output-memo-$index'),
            label: ScreenCopy.memo,
            divider: false,
            stackedValue: true,
            value: Text(
              memoDirectionalText(memo.displayText),
              semanticsLabel: memo.displayText,
              textAlign: TextAlign.start,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: context.secondaryText,
                fontSize: 16,
                height: 22 / 16,
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

class _OpaqueZeroOutputBlock extends StatelessWidget {
  const _OpaqueZeroOutputBlock({required this.output});

  final SpendOpaqueZeroOutput output;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Padding(
      key: ValueKey('opaque-zero-output-${output.pool.name}'),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            ScreenCopy.zeroValueShieldedOutput,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 16,
              height: 21 / 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            ScreenCopy.opaqueZeroOutputDetail,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: context.secondaryText,
              fontSize: 16,
              height: 19 / 16,
            ),
          ),
          const SizedBox(height: 6),
          VaultFactRow(
            label: ScreenCopy.outputs,
            value: '${output.count} · ${_pool(output.pool)}',
          ),
        ],
      ),
    ),
  );
}

String _outputTitle(
  VerifiedValueOutput output,
  List<VerifiedValueOutput> outputs,
) {
  final recipients = outputs
      .where(
        (candidate) => candidate.ownership == VerifiedOutputOwnership.recipient,
      )
      .toList();
  final retained = outputs
      .where(
        (candidate) => candidate.ownership == VerifiedOutputOwnership.retained,
      )
      .toList();
  if (output.role == SpendOutputRole.ownedInternal && !output.isMoveTarget) {
    return ScreenCopy.change;
  }
  if (output.ownership == VerifiedOutputOwnership.recipient) {
    return ScreenCopy.recipientOrdinal(recipients.indexOf(output) + 1);
  }
  return retained.length == 1
      ? ScreenCopy.backToYou
      : ScreenCopy.backToYouOf(retained.indexOf(output) + 1, retained.length);
}
