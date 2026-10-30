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
import 'vault_icon.dart';

/// Presents the immutable review, with no transaction or authority changes.
class SpendReviewDetails extends StatelessWidget {
  const SpendReviewDetails({
    super.key,
    required this.review,
    required this.outputs,
    this.outputIndexOffset = 0,
    this.singleSendAccountLabel,
    this.isPassphraseWallet = false,
  });
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;
  final String? singleSendAccountLabel;
  final bool isPassphraseWallet;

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
            isPassphraseWallet: isPassphraseWallet,
            outputIndexOffset: outputIndexOffset,
          ),
        ],
        if (singleSendAccountLabel != null)
          _SingleSendLowerDetails(
            review: review,
            inputs: inputs,
            balances: balances,
            outputs: outputs,
            outputIndexOffset: outputIndexOffset,
            hashBuilder: _hash,
          )
        else ...[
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
                    for (final (index, input)
                        in review.transparentInputs.indexed)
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
                  _hash(
                    context,
                    ScreenCopy.parentEffectHash(index + 1),
                    parent,
                  ),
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
  });

  final SpendReview review;
  final List<SpendInput> inputs;
  final List<SpendPoolBalance> balances;
  final List<VerifiedValueOutput> outputs;
  final int outputIndexOffset;
  final _HashBuilder hashBuilder;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.reviewFundingDetails,
          child: _SingleSendSection(
            key: const ValueKey('single-send-funding'),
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
                  label: balance.netZat > 0
                      ? ScreenCopy.netOut
                      : balance.netZat < 0
                      ? ScreenCopy.netIn
                      : ScreenCopy.net,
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
            ],
          ),
        ),
        _SingleSendSection(
          key: const ValueKey('single-send-fee-expiry'),
          title: ScreenCopy.feeAndExpiry,
          children: [
            _SingleSendFactRow(
              key: const ValueKey('single-send-fee-0'),
              label: ScreenCopy.networkFee,
              amount: review.feeZat,
            ),
            _SingleSendFactRow(
              key: const ValueKey('single-send-fee-1'),
              label: ScreenCopy.expiresAtBlock,
              value: '${review.expiryHeight}',
              divider: review.scope is DependentSpendScope,
            ),
            if (review.scope case final DependentSpendScope scope) ...[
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
        _SingleSendSection(
          key: const ValueKey('review-inputs'),
          title: ScreenCopy.inputs,
          children: [
            _SingleSendNote(
              ScreenCopy.inputCount(
                inputs.length + review.transparentInputs.length,
              ),
            ),
            for (final pool in SpendPool.values)
              if (inputs.any((input) => input.pool == pool) ||
                  (pool == SpendPool.transparent &&
                      review.transparentInputs.isNotEmpty)) ...[
                _SingleSendPoolLabel(_pool(pool)),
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
        _SingleSendSection(
          key: const ValueKey('single-send-outputs'),
          title: ScreenCopy.outputs,
          children: [
            for (final (index, output) in outputs.indexed)
              _SingleSendOutputRow(
                output: output,
                title: _outputTitle(output, outputs),
                index: index,
                semanticIndex: outputIndexOffset + index,
                divider: index != outputs.length - 1,
              ),
          ],
        ),
        _SingleSendSection(
          key: const ValueKey('single-send-technical'),
          title: ScreenCopy.technicalDetails,
          children: [
            ExpansionTile(
              key: const ValueKey('review-technical-details'),
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              collapsedIconColor: Theme.of(context).colorScheme.onSurface,
              iconColor: Theme.of(context).colorScheme.onSurface,
              title: Text(
                ScreenCopy.hashesAndMemoBytes,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 15,
                  height: 22 / 15,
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

class _SingleSendSection extends StatelessWidget {
  const _SingleSendSection({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 2),
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: HazeSheetTokens.groupTitle.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              letterSpacing: .2,
            ),
          ),
        ),
      ),
      ...children,
    ],
  );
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
        ? HazeAmountText(
            amount!,
            sign: sign,
            textAlign: TextAlign.end,
            style: HazeType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
            ),
          )
        : Text(
            value!,
            textAlign: TextAlign.end,
            style: HazeType.value.copyWith(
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
          fontSize: 15,
          height: 22 / 15,
          fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
        ),
      );
      final stacked = HazeFactRow.stacks(context, bounds.maxWidth);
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
        fontSize: 13,
        height: 18 / 13,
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
        fontSize: 13,
        height: 19 / 13,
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
          value: HazeAmountText(
            amount,
            textAlign: TextAlign.end,
            style: HazeType.value.copyWith(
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
  });

  final VerifiedValueOutput output;
  final String title;
  final int index;
  final int semanticIndex;
  final bool divider;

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
          value: HazeAmountText(
            output.amountZat,
            textAlign: TextAlign.end,
            style: HazeType.value.copyWith(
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
                fontSize: 13,
                height: 19 / 13,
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
              fontSize: 13,
              height: 19 / 13,
            ),
          ),
        if (output.address case final address?
            when output.ownership == VerifiedOutputOwnership.retained) ...[
          const SizedBox(height: 6),
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewOutputAddress(semanticIndex),
            child: HazeChunkedValue(
              address,
              semanticsLabel: ScreenCopy.fullAddress(address),
              style: HazeType.value.copyWith(fontSize: 14, height: 22 / 14),
            ),
          ),
        ],
      ],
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

class _SingleSendSummary extends StatelessWidget {
  const _SingleSendSummary({
    required this.review,
    required this.outputs,
    required this.accountLabel,
    required this.isPassphraseWallet,
    required this.outputIndexOffset,
  });

  final SpendReview review;
  final List<VerifiedValueOutput> outputs;
  final String accountLabel;
  final bool isPassphraseWallet;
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
            child: _SummaryRow(
              label: ScreenCopy.signingWith,
              flexibleValue: true,
              value: ReviewSigningAccountValue(
                accountLabel: accountLabel,
                isPassphraseWallet: isPassphraseWallet,
              ),
            ),
          ),
          _summaryTextRow(
            context,
            ScreenCopy.networkLabel,
            _network(review.network),
          ),
          _summaryAmountRow(
            context,
            ScreenCopy.toRecipient,
            review.externalPaymentZat,
          ),
          _summaryAmountRow(context, ScreenCopy.networkFee, review.feeZat),
          _summaryAmountRow(
            context,
            ScreenCopy.intentTotal,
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
    this.flexibleValue = false,
    this.semanticsIdentifier,
  });

  final String label;
  final Widget value;
  final bool strong;
  final bool divider;
  final bool flexibleValue;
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
                    if (flexibleValue) Flexible(child: value) else value,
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
              child: VaultIcon(
                publicRecipient ? VaultGlyph.globe : VaultGlyph.shield,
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
