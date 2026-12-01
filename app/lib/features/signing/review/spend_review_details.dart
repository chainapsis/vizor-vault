import 'package:material_ui/material_ui.dart';

import '../../../core/review/review_format.dart' show formatZat;
import '../../../core/review/spend_review.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/widgets/vault_components.dart';
import 'review_details_components.dart';
import 'review_presentation.dart' show memoDirectionalText;
import 'review_route.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import 'verified_value_flow.dart';
import '../../../core/design/widgets/vault_icon.dart';

/// Presents the immutable review, with no transaction or authority changes.
class SpendReviewDetails extends StatelessWidget {
  const SpendReviewDetails({
    super.key,
    required this.review,
    required this.outputs,
    this.outputIndexOffset = 0,
    this.singleSendAccountLabel,
    this.walletName,
    this.isPassphraseWallet = false,
    this.showFeeWarning = true,
    this.changeIndexUnusualOverride,
    this.showChangeIndexWarning = true,
  });
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;
  final String? singleSendAccountLabel;
  final String? walletName;
  final bool isPassphraseWallet;
  final bool showFeeWarning;
  final bool? changeIndexUnusualOverride;
  final bool showChangeIndexWarning;

  @override
  Widget build(BuildContext context) {
    final signingLabel = walletName ?? singleSendAccountLabel;
    final inputs = review.inputs
        .where((i) => i.authorization == SpendInputAuthorization.required)
        .toList();
    final balances = review.poolBalances
        .where((b) => b.inputZat != 0 || b.outputZat != 0)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (signingLabel != null)
          SpendReviewSummary(
            review: review,
            outputs: outputs,
            accountLabel: isPassphraseWallet && walletName == null
                ? ModelCopy.account0
                : signingLabel,
            isPassphraseWallet: isPassphraseWallet,
            showFeeWarning: showFeeWarning,
            changeIndexUnusual: showChangeIndexWarning
                ? changeIndexUnusualOverride ?? review.changeIndexUnusual
                : false,
            outputIndexOffset: outputIndexOffset,
          ),
        _SingleSendLowerDetails(
          review: review,
          showFeeWarning: showFeeWarning && signingLabel == null,
          inputs: inputs,
          balances: balances,
          outputs: outputs,
          outputIndexOffset: outputIndexOffset,
          hashBuilder: _hash,
        ),
      ],
    );
  }

  Widget _hash(BuildContext context, String label, List<int> value) => Padding(
    padding: const EdgeInsets.only(bottom: VaultSpacing.md),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Theme.of(context).textTheme.titleMedium),
        VaultChunkedValue(
          value.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        ),
      ],
    ),
  );
}

typedef _HashBuilder = Widget Function(
  BuildContext context,
  String label,
  List<int> value,
);

/// Board-matched lower details for the approved single-send sheet only.
class _SingleSendLowerDetails extends StatelessWidget {
  const _SingleSendLowerDetails({
    required this.review,
    required this.inputs,
    required this.balances,
    required this.outputs,
    required this.outputIndexOffset,
    required this.hashBuilder,
    required this.showFeeWarning,
  });

  final SpendReview review;
  final List<SpendInput> inputs;
  final List<SpendPoolBalance> balances;
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;
  final _HashBuilder hashBuilder;
  final bool showFeeWarning;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VaultIdentifiedSemantics(
          key: ValueKey(
            'review-value-bar-${inputs.fold<int>(0, (sum, input) => sum + input.valueZat) + review.transparentInputs.fold<int>(0, (sum, input) => sum + input.valueZat)}',
          ),
          identifier: VaultSemanticIds.reviewFundingDetails,
          child: ReviewSheetSection(
            key: const ValueKey('single-send-funding'),
            grouped: true,
            title: ScreenCopy.funding,
            children: [
              for (final balance in balances) ...[
                _SingleSendPoolLabel(_pool(balance.pool)),
                _SingleSendFactRow(
                  key: ValueKey(
                    'single-send-funding-${balance.pool.name}-inputs',
                  ),
                  label: ScreenCopy.inputs,
                  amount: balance.inputZat,
                ),
                _SingleSendFactRow(
                  key: ValueKey(
                    'single-send-funding-${balance.pool.name}-outputs',
                  ),
                  label: ScreenCopy.outputs,
                  amount: balance.outputZat,
                ),
                _SingleSendFactRow(
                  key: ValueKey('single-send-funding-${balance.pool.name}-net'),
                  label: ScreenCopy.net,
                  amount: balance.netZat.abs(),
                  sign: balance.netZat > 0
                      ? '+'
                      : balance.netZat < 0
                      ? '\u2212'
                      : '',
                  strong: true,
                  divider: false,
                ),
              ],
              const _SingleSendNote(ScreenCopy.poolNetDetail),
              if (review.payments.isEmpty)
                _SingleSendNote(
                  review.transparentInputs.isNotEmpty ||
                          outputs.any(
                            (o) => o.poolLabel == ScreenCopy.transparent,
                          )
                      ? ScreenCopy.transparentAmountsDetail
                      : review.poolBalances.where((b) => b.netZat != 0).length >
                            1
                      ? ScreenCopy.shieldedRecipientsCrossPoolDetail
                      : ScreenCopy.staysInWallet,
                ),
            ],
          ),
        ),
        ReviewSheetSection(
          key: const ValueKey('single-send-fee-expiry'),
          grouped: true,
          title: ScreenCopy.feeAndExpiry,
          children: [
            _SingleSendFactRow(
              key: const ValueKey('single-send-fee-0'),
              label: ScreenCopy.networkFee,
              amount: review.feeZat,
            ),
            if (showFeeWarning && review.feeAboveStandard)
              const NetworkFeeWarning(),
            _SingleSendFactRow(
              key: const ValueKey('single-send-fee-1'),
              label: ScreenCopy.expiryLabel(review.expiryHeight),
              value: ScreenCopy.expiryValue(review.expiryHeight),
              divider: review.scope is DependentSpendScope,
            ),
            if (review.scope case final DependentSpendScope scope) ...[
              _SingleSendNote(
                ScreenCopy.stageAndPart(
                  scope.stageIndex + 1,
                  scope.partIndex + 1,
                ),
              ),
              _SingleSendFactRow(
                key: const ValueKey('single-send-fee-2'),
                label: ScreenCopy.scheduledAtBlock,
                value: '${scope.scheduledHeight}',
              ),
              _SingleSendFactRow(
                key: const ValueKey('single-send-fee-3'),
                label: ScreenCopy.targetBlock,
                value: '${scope.targetHeight}',
                divider: false,
              ),
            ],
            const _SingleSendNote(ScreenCopy.offlineChainLimit),
            if (review.scope is DependentSpendScope)
              const _SingleSendNote(ScreenCopy.scheduleDetail),
          ],
        ),
        ReviewSheetSection(
          key: const ValueKey('review-inputs'),
          grouped: true,
          title: ScreenCopy.inputs,
          children: [
            if (inputs.any(
              (input) =>
                  input.addressSource != SpendInputAddressSource.standard,
            ))
              _SingleSendNote(
                inputs
                                .map(
                                  (input) =>
                                      input.addressSource ==
                                      SpendInputAddressSource.standard,
                                )
                                .toSet()
                                .length >
                            1 ||
                        review.transparentInputs.isNotEmpty
                    ? ScreenCopy.mixedAddresses
                    : ScreenCopy.oneTimeAddress,
              ),
            _SingleSendNote(
              ScreenCopy.inputCount(
                inputs.length + review.transparentInputs.length,
              ),
            ),
            for (final pool in SpendPool.values)
              if (inputs.any((input) => input.pool == pool) ||
                  (pool == SpendPool.transparent &&
                      review.transparentInputs.isNotEmpty)) ...[
                _SingleSendPoolLabel(
                  pool == SpendPool.sapling
                      ? '${ScreenCopy.sapling} · ${ScreenCopy.inputCount(inputs.where((input) => input.pool == pool).length)}'
                      : _pool(pool),
                ),
                for (final (index, input) in inputs.indexed)
                  if (input.pool == pool)
                    _SingleSendInputRow(
                      ordinal: index + 1,
                      amount: input.valueZat,
                      kind: pool == SpendPool.transparent
                          ? ReviewInputAddressKind.transparent
                          : input.addressSource ==
                                SpendInputAddressSource.standard
                          ? ReviewInputAddressKind.shielded
                          : ReviewInputAddressKind.oneTime,
                      divider:
                          inputs.any(
                            (candidate) =>
                                candidate.pool == pool &&
                                inputs.indexOf(candidate) > index,
                          ) ||
                          pool == SpendPool.transparent &&
                              review.transparentInputs.isNotEmpty,
                    ),
                if (pool == SpendPool.transparent)
                  for (final (index, input) in review.transparentInputs.indexed)
                    _SingleSendInputRow(
                      ordinal: inputs.length + index + 1,
                      amount: input.valueZat,
                      kind: ReviewInputAddressKind.transparent,
                      divider: index != review.transparentInputs.length - 1,
                    ),
              ],
          ],
        ),
        ReviewSheetSection(
          key: const ValueKey('single-send-outputs'),
          grouped: true,
          title: ScreenCopy.outputs,
          children: [
            for (final (index, output) in outputs.indexed)
              _SingleSendOutputRow(
                output: output,
                title: _outputTitle(output, outputs),
                index: index,
                semanticIndex: outputIndexOffset + index,
                retainedLegendLabel:
                    output.ownership == VerifiedOutputOwnership.retained &&
                        outputs
                                .where(
                                  (o) =>
                                      o.ownership ==
                                      VerifiedOutputOwnership.retained,
                                )
                                .length >
                            1
                    ? ScreenCopy.backToYouOf(
                        outputs
                                .where(
                                  (o) =>
                                      o.ownership ==
                                      VerifiedOutputOwnership.retained,
                                )
                                .toList()
                                .indexOf(output) +
                            1,
                        outputs
                            .where(
                              (o) =>
                                  o.ownership ==
                                  VerifiedOutputOwnership.retained,
                            )
                            .length,
                      )
                    : null,
                divider: index != outputs.length - 1,
              ),
            if (outputs.isNotEmpty && review.opaqueZeroOutputs.isNotEmpty)
              const Divider(height: 1),
            for (final (index, opaque) in review.opaqueZeroOutputs.indexed) ...[
              if (index > 0) const Divider(height: 1),
              _OpaqueZeroOutputBlock(output: opaque),
            ],
          ],
        ),
        ReviewSheetSection(
          key: const ValueKey('single-send-technical'),
          title: ScreenCopy.technicalDetails,
          children: [
            VaultDisclosureRow(
              key: const ValueKey('review-technical-details'),
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              title: Text(
                ScreenCopy.hashesAndMemoBytes,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 16,
                  height: 22 / 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
              children: [
                if (review.scope case final DependentSpendScope scope)
                  for (final (index, parent)
                      in scope.parentEffectHashes.indexed)
                    hashBuilder(
                      context,
                      ScreenCopy.parentEffectHash(index + 1),
                      parent,
                    ),
                hashBuilder(
                  context,
                  ScreenCopy.requestDigest,
                  review.requestDigest,
                ),
                hashBuilder(context, ScreenCopy.effectHash, review.effectHash),
                hashBuilder(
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
        ),
      ],
    );
  }
}

class _SingleSendFactRow extends StatelessWidget {
  const _SingleSendFactRow({
    super.key,
    required this.label,
    this.amount,
    this.value,
    this.sign = '',
    this.strong = false,
    this.divider = true,
  }) : assert(amount != null || value != null);

  final String label;
  final int? amount;
  final String? value;
  final String sign;
  final bool strong;
  final bool divider;

  @override
  Widget build(BuildContext context) => _SingleSendRow(
    label: label,
    strong: strong,
    divider: divider,
    value: amount != null
        ? VaultAmountText(
            amount!,
            sign: sign,
            textAlign: TextAlign.end,
            style: VaultType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
            ),
          )
        : Text(
            value!,
            textAlign: TextAlign.end,
            style: VaultType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
            ),
          ),
  );
}

class _SingleSendRow extends StatelessWidget {
  const _SingleSendRow({
    super.key,
    required this.label,
    required this.value,
    this.strong = false,
    this.divider = true,
    this.minHeight = 48,
  });

  final String label;
  final Widget value;
  final bool strong;
  final bool divider;
  final double minHeight;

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
      final stacked = VaultFactRow.stacks(context, bounds.maxWidth);
      return Container(
        constraints: BoxConstraints(minHeight: minHeight),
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
                  const SizedBox(height: VaultSpacing.xxs),
                  value,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: labelWidget),
                  const SizedBox(width: VaultSpacing.sm),
                  value,
                ],
              ),
      );
    },
  );
}

class _SingleSendPoolLabel extends StatelessWidget {
  const _SingleSendPoolLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: context.secondaryText,
        fontSize: 16,
        height: 18 / 16,
      ),
    ),
  );
}

class _SingleSendNote extends StatelessWidget {
  const _SingleSendNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: context.secondaryText,
        fontSize: 16,
        height: 19 / 16,
      ),
    ),
  );
}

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

/// A transaction-member-level retained-value fact. The unusual-index warning
/// belongs to this verified aggregate and never claims which internal output
/// carries the high child index.
class SpendRetainedSummary extends StatelessWidget {
  const SpendRetainedSummary({
    super.key,
    required this.outputs,
    required this.changeIndexUnusual,
    this.primary = false,
  });

  final List<VerifiedValueOutput> outputs;
  final bool changeIndexUnusual;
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
        if (changeIndexUnusual) const ChangeIndexUnusualWarning(),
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
    this.showFeeWarning = true,
    this.showDebit = true,
    this.changeIndexUnusual,
  });

  final bool showSigningAccount, showFee, showDebit, showFeeWarning;
  final bool? changeIndexUnusual;
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final String accountLabel;
  final bool isPassphraseWallet;
  final int outputIndexOffset;

  @override
  Widget build(BuildContext context) {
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
          if (showFee && showFeeWarning && review.feeAboveStandard)
            const NetworkFeeWarning(),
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
            changeIndexUnusual: changeIndexUnusual ?? review.changeIndexUnusual,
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
        ? (
            ScreenCopy.shieldedRecipient,
            ScreenCopy.shieldedRecipientCrossPoolDetail,
          )
        : (ScreenCopy.privatePayment, null);
    final iconColor = publicRecipient
        ? context.warningMark
        : Theme.of(context).brightness == Brightness.dark
        ? AppColors.recipientShieldedDark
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
              formatZat(output.amountZat),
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

String _network(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};

String _pool(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};
