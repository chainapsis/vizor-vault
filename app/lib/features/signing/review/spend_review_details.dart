import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/review/spend_review.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/widgets/vault_components.dart';
import 'review_details_components.dart';
import 'review_presentation.dart' show memoDirectionalText;
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import 'verified_value_flow.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/theme/tokens.dart';

part 'single_send_fact_rows.dart';
part 'single_send_input_output_rows.dart';
part 'spend_review_summaries.dart';

/// Presents the immutable review, with no transaction or authority changes.
class SpendReviewDetails extends StatelessWidget {
  const SpendReviewDetails({
    super.key,
    required this.review,
    required this.outputs,
    this.retainedZat,
    this.outputIndexOffset = 0,
    this.singleSendAccountLabel,
    this.walletName,
    this.isPassphraseWallet = false,
  }) : assert(
         (walletName == null && singleSendAccountLabel == null) ||
             retainedZat != null,
         'The signing summary presents Rust\'s retained amount.',
       );
  final SpendReview review;
  final List<VerifiedValueOutput> outputs;

  /// Rust's retained amount, presented with the signing summary.
  final int? retainedZat;
  final int outputIndexOffset;
  final String? singleSendAccountLabel;
  final String? walletName;
  final bool isPassphraseWallet;

  @override
  Widget build(BuildContext context) => ReviewCurrency(
    network: review.network,
    child: Builder(builder: _build),
  );
  Widget _build(BuildContext context) {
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
            retainedZat: retainedZat!,
            accountLabel: isPassphraseWallet && walletName == null
                ? ModelCopy.account0
                : signingLabel,
            isPassphraseWallet: isPassphraseWallet,
            outputIndexOffset: outputIndexOffset,
          ),
        _SingleSendLowerDetails(
          review: review,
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
          key: const ValueKey('single-send-funding-details'),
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
                  review.quantumSafeInputs.isNotEmpty ||
                          review.transparentInputs.isNotEmpty ||
                          outputs.any(
                            (o) => o.poolLabel == ScreenCopy.transparent,
                          )
                      ? ScreenCopy.transparentAmountsDetail
                      : review.movesBetweenPools
                      ? ScreenCopy.crossPoolDisclosure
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
                inputs.length +
                    review.transparentInputs.length +
                    review.quantumSafeInputs.length,
              ),
            ),
            if (review.quantumSafeInputs.isNotEmpty) ...[
              const _SingleSendPoolLabel(ScreenCopy.quantumSafeFunds),
              for (final (index, input) in review.quantumSafeInputs.indexed)
                _SingleSendInputRow(
                  ordinal: input.actionIndex + 1,
                  amount: input.valueZat,
                  kind: ReviewInputAddressKind.quantumSafe,
                  divider: index != review.quantumSafeInputs.length - 1,
                ),
            ],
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
