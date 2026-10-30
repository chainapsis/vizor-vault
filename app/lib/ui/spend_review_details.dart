import 'package:flutter/material.dart';

import '../data/review.dart' show formatZat;
import '../data/spend_review.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'review_details_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';
import 'verified_value_flow.dart';

/// Presents the immutable review, with no transaction or authority changes.
class SpendReviewDetails extends StatelessWidget {
  const SpendReviewDetails({
    super.key,
    required this.review,
    required this.outputs,
    this.outputIndexOffset = 0,
    this.singleSendAccountLabel,
  });
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;
  final String? singleSendAccountLabel;

  @override
  Widget build(BuildContext context) {
    final inputs = review.inputs
        .where((i) => i.authorization == SpendInputAuthorization.required)
        .toList();
    final balances = review.poolBalances
        .where((b) => b.inputZat != 0 || b.outputZat != 0)
        .toList();
    final valueStyle = HazeType.value.copyWith(fontWeight: FontWeight.w600);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (singleSendAccountLabel case final accountLabel?) ...[
          _SingleSendSummary(
            review: review,
            outputs: outputs,
            accountLabel: accountLabel,
            outputIndexOffset: outputIndexOffset,
          ),
          const SizedBox(height: HazeSpacing.lg),
        ],
        VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.reviewFundingDetails,
          child: ReviewDetailsSection(
            title: ScreenCopy.funding,
            children: [
              for (final (index, balance) in balances.indexed) ...[
                if (index > 0) const Divider(height: HazeSpacing.lg),
                Text(
                  _pool(balance.pool),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: HazeSpacing.sm),
                _money(ScreenCopy.inputs, balance.inputZat),
                const SizedBox(height: HazeSpacing.xs),
                _money(ScreenCopy.outputs, balance.outputZat),
                const Divider(height: HazeSpacing.lg),
                HazeFactRow(
                  label: balance.netZat > 0
                      ? ScreenCopy.netOut
                      : balance.netZat < 0
                      ? ScreenCopy.netIn
                      : ScreenCopy.net,
                  labelStyle: const TextStyle(fontWeight: FontWeight.w600),
                  valueChild: HazeAmountText(
                    balance.netZat.abs(),
                    sign: balance.netZat > 0
                        ? '+'
                        : balance.netZat < 0
                        ? '\u2212'
                        : '',
                    style: valueStyle,
                  ),
                ),
              ],
              const SizedBox(height: HazeSpacing.sm),
              const Text(ScreenCopy.poolNetDetail),
            ],
          ),
        ),
        ReviewDetailsSection(
          title: ScreenCopy.feeAndExpiry,
          children: [
            _money(ScreenCopy.networkFee, review.feeZat, bold: true),
            const Divider(height: HazeSpacing.lg),
            const Text(ScreenCopy.offlineChainLimit),
            const SizedBox(height: HazeSpacing.sm),
            HazeFactRow(
              label: ScreenCopy.expiresAtBlock,
              value: '${review.expiryHeight}',
            ),
            if (review.scope case final DependentSpendScope scope) ...[
              HazeFactRow(
                label: ScreenCopy.scheduledAtBlock,
                value: '${scope.scheduledHeight}',
              ),
              HazeFactRow(
                label: ScreenCopy.targetBlock,
                value: '${scope.targetHeight}',
              ),
              const Text(ScreenCopy.scheduleDetail),
            ],
          ],
        ),
        ReviewDetailsSection(
          key: const ValueKey('review-inputs'),
          title: ScreenCopy.inputs,
          children: [
            Text(
              ScreenCopy.inputCount(
                inputs.length + review.transparentInputs.length,
              ),
            ),
            for (final pool in SpendPool.values)
              if (inputs.any((i) => i.pool == pool) ||
                  (pool == SpendPool.transparent &&
                      review.transparentInputs.isNotEmpty)) ...[
                const SizedBox(height: HazeSpacing.sm),
                Text(
                  _pool(pool),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                for (final (index, input) in inputs.indexed)
                  if (input.pool == pool)
                    _InputRow(
                      ordinal: index + 1,
                      amount: input.valueZat,
                      kind: pool == SpendPool.transparent
                          ? ReviewInputAddressKind.transparent
                          : input.addressSource ==
                                SpendInputAddressSource.standard
                          ? ReviewInputAddressKind.shielded
                          : ReviewInputAddressKind.oneTime,
                    ),
                if (pool == SpendPool.transparent)
                  for (final (index, input) in review.transparentInputs.indexed)
                    _InputRow(
                      ordinal: inputs.length + index + 1,
                      amount: input.valueZat,
                      kind: ReviewInputAddressKind.transparent,
                    ),
              ],
          ],
        ),
        ReviewDetailsSection(
          title: ScreenCopy.outputs,
          children: [
            VerifiedOutputDetails(
              outputs: outputs,
              outputIndexOffset: outputIndexOffset,
            ),
          ],
        ),
        ReviewTechnicalDetails(
          children: [
            if (review.scope case final DependentSpendScope scope)
              for (final (index, parent) in scope.parentEffectHashes.indexed)
                _hash(context, ScreenCopy.parentEffectHash(index + 1), parent),
            _hash(context, ScreenCopy.requestDigest, review.requestDigest),
            _hash(context, ScreenCopy.effectHash, review.effectHash),
            _hash(
              context,
              ScreenCopy.shieldedSignatureHash,
              review.shieldedSighash,
            ),
            VerifiedOutputMemoDetails(
              outputs: outputs,
              outputIndexOffset: outputIndexOffset,
            ),
          ],
        ),
      ],
    );
  }

  Widget _money(String label, int amount, {bool bold = false}) => HazeFactRow(
    label: label,
    labelStyle: bold ? const TextStyle(fontWeight: FontWeight.w600) : null,
    valueChild: HazeAmountText(
      amount,
      style: HazeType.value.copyWith(fontWeight: bold ? FontWeight.w600 : null),
    ),
  );
  Widget _hash(BuildContext context, String label, List<int> value) => Padding(
    padding: const EdgeInsets.only(bottom: HazeSpacing.md),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        HazeChunkedValue(
          value.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        ),
      ],
    ),
  );
}

class _SingleSendSummary extends StatelessWidget {
  const _SingleSendSummary({
    required this.review,
    required this.outputs,
    required this.accountLabel,
    required this.outputIndexOffset,
  });

  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final String accountLabel;
  final int outputIndexOffset;

  @override
  Widget build(BuildContext context) {
    final recipients = outputs
        .where(
          (output) => output.ownership == VerifiedOutputOwnership.recipient,
        )
        .toList(growable: false);
    final retained = outputs
        .where((output) => output.ownership == VerifiedOutputOwnership.retained)
        .toList(growable: false);
    final retainedZat = retained.fold<int>(
      0,
      (sum, output) => sum + output.amountZat,
    );
    final publicSource =
        review.transparentInputs.isNotEmpty ||
        retained.any((output) => output.poolLabel == ScreenCopy.transparent);
    final crossPool =
        review.poolBalances.where((balance) => balance.netZat != 0).length > 1;

    return Semantics(
      key: const ValueKey('verified-value-flow'),
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: const ValueKey('verified-value-source'),
            identifier: VaultSemanticIds.reviewSource,
            container: true,
            child: _summaryTextRow(
              context,
              ScreenCopy.signingWith,
              ScreenCopy.accountAndNetwork(
                accountLabel,
                _network(review.network),
              ),
            ),
          ),
          _summaryAmountRow(
            context,
            ScreenCopy.toRecipient,
            review.externalPaymentZat,
          ),
          _summaryAmountRow(context, ScreenCopy.networkFee, review.feeZat),
          _summaryAmountRow(
            context,
            ScreenCopy.totalLeaving(accountLabel),
            review.externalDebitZat,
            strong: true,
            semanticsIdentifier: VaultSemanticIds.reviewTotalDebit,
          ),
          if (retainedZat > 0)
            _summaryAmountRow(
              context,
              ScreenCopy.backToYou,
              retainedZat,
              divider: false,
            ),
          for (final (index, recipient) in recipients.indexed) ...[
            const SizedBox(height: HazeSpacing.md),
            _RecipientSummary(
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
      _SummaryRow(
        label: label,
        value: Text(
          value,
          textAlign: TextAlign.end,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 15,
            height: 22 / 15,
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
  }) => _SummaryRow(
    label: label,
    strong: strong,
    divider: divider,
    semanticsIdentifier: semanticsIdentifier,
    value: HazeAmountText(
      amount,
      textAlign: TextAlign.end,
      style: HazeType.value.copyWith(
        fontSize: 14,
        height: 22 / 14,
        fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
      ),
    ),
  );
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.label,
    required this.value,
    this.strong = false,
    this.divider = true,
    this.semanticsIdentifier,
  });

  final String label;
  final Widget value;
  final bool strong;
  final bool divider;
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
          fontSize: 15,
          height: 22 / 15,
          fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
        ),
      );
      final stacked = HazeFactRow.stacks(context, bounds.maxWidth);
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
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    labelWidget,
                    const SizedBox(height: HazeSpacing.xxs),
                    value,
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: labelWidget),
                    const SizedBox(width: HazeSpacing.sm),
                    value,
                  ],
                ),
        ),
      );
    },
  );
}

class _RecipientSummary extends StatelessWidget {
  const _RecipientSummary({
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
    final (title, body) = publicRecipient
        ? (ScreenCopy.publicRecipient, ScreenCopy.publicRecipientDetail)
        : publicSource
        ? (ScreenCopy.includesPublicFunds, ScreenCopy.transparentAmountsDetail)
        : crossPool
        ? (
            ScreenCopy.shieldedRecipient,
            ScreenCopy.shieldedRecipientCrossPoolDetail,
          )
        : (ScreenCopy.privatePayment, null);
    final iconColor = publicRecipient
        ? context.warningMark
        : Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFFCF92A8)
        : AppColors.accent;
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
              formatZat(output.amountZat),
            ),
            excludeSemantics: true,
            header: true,
            child: Text(
              [heading, ?output.poolLabel].join(' · '),
              style: HazeSheetTokens.groupTitle,
            ),
          ),
        ),
        const SizedBox(height: HazeSpacing.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Icon(
                publicRecipient ? Icons.public_outlined : Icons.shield_outlined,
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
                      fontSize: 15,
                      height: 20 / 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (body != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      body,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontSize: 13, height: 19 / 13),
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
            child: HazeChunkedValue(
              address,
              semanticsLabel: ScreenCopy.fullAddress(address),
              style: HazeType.value.copyWith(fontSize: 14, height: 22 / 14),
            ),
          ),
        ],
        const SizedBox(height: HazeSpacing.xs),
        _SummaryRow(
          label: ScreenCopy.memo,
          divider: false,
          value: Text(
            output.memo?.displayText ?? ScreenCopy.intentNone,
            textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: context.secondaryText,
              fontSize: 15,
              height: 22 / 15,
            ),
          ),
        ),
      ],
    );
  }
}

String _network(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};

class _InputRow extends StatelessWidget {
  const _InputRow({
    required this.ordinal,
    required this.amount,
    required this.kind,
  });
  final int ordinal, amount;
  final ReviewInputAddressKind kind;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: HazeSpacing.xs),
    child: HazeFactRow(
      key: ValueKey('review-input-$ordinal'),
      label: ScreenCopy.inputOrdinal(ordinal),
      labelChild: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ScreenCopy.inputOrdinal(ordinal),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: HazeSpacing.xxs),
          ReviewInputAddressBadge(kind: kind),
        ],
      ),
      valueChild: HazeAmountText(amount, style: HazeType.value),
    ),
  );
}

String _pool(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};
