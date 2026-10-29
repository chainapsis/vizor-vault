import 'package:flutter/material.dart';

import '../data/spend_review.dart';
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
  });
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;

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
            if (review.internalOutputs.isEmpty) _money(ScreenCopy.backToYou, 0),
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
