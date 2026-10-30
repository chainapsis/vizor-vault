import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/native_signing_round_review.dart';
import '../data/spend_review.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'review_details_components.dart';
import 'verified_value_flow.dart';
import 'review_route.dart';
import 'task_components.dart';
import 'spend_review_details.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

class SigningRoundReviewBody extends StatelessWidget {
  const SigningRoundReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.isPassphraseWallet = false,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });
  final NativeSigningRoundReview review;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
  final bool showSigningAccount;
  final String? detailsSemanticsIdentifier;
  @override
  Widget build(BuildContext context) {
    if (review.voting case final voting?) {
      return _VotingRoundReviewBody(
        review: voting,
        requestIndex: review.roundIndex,
        requestCount: review.roundCount,
        accountName: accountName,
        isPassphraseWallet: isPassphraseWallet,
        showSigningAccount: showSigningAccount,
        detailsSemanticsIdentifier: detailsSemanticsIdentifier,
      );
    }
    if (review.members.length == 1) {
      final memberReview = review.members.single.review.review;
      final multiRoundMove =
          review.roundCount > 1 &&
          (memberReview.orchardToIronwoodOutput != null ||
              (memberReview.payments.isEmpty &&
                  memberReview.internalOutputs.isNotEmpty));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SpendReviewBody(
            review: memberReview,
            accountName: accountName,
            isPassphraseWallet: isPassphraseWallet,
            showSigningAccount: showSigningAccount,
            actionOverride: multiRoundMove ? ScreenCopy.move : null,
            detailsSemanticsIdentifier: detailsSemanticsIdentifier,
          ),
          if (review.intermediates.isNotEmpty)
            _RoundDependencies(review: review),
        ],
      );
    }
    final payments = [
      for (final member in review.members) ...member.review.review.payments,
    ];
    final roundInputs = [
      for (final member in review.members) ..._realInputs(member.review.review),
    ];
    final roundHasTransparent = review.members.any(
      (member) => member.review.review.transparentInputs.isNotEmpty,
    );
    final addressSource = _inputSourceSummary(
      roundInputs,
      hasTransparent: roundHasTransparent,
    );
    final publicRecipient = payments.any(
      (output) => output.pool == SpendPool.transparent,
    );
    final publicFunds = review.members.any(
      (m) =>
          m.review.review.transparentInputs.isNotEmpty ||
          m.review.review.internalOutputs.any(
            (o) => o.pool == SpendPool.transparent,
          ),
    );
    final crossPool = review.members.any(
      (m) =>
          m.review.review.poolBalances.where((p) => p.netZat != 0).length > 1,
    );
    final memberPaymentOffsets = <int>[];
    final memberOutputOffsets = <int>[];
    var paymentOffset = 0;
    var outputOffset = 0;
    for (final member in review.members) {
      memberPaymentOffsets.add(paymentOffset);
      memberOutputOffsets.add(outputOffset);
      outputOffset +=
          member.review.review.payments.length +
          member.review.review.internalOutputs.length;
      paymentOffset += member.review.review.payments.length;
    }
    // Dependent members can spend each other's outputs. Do not sum their inputs.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (review.externalOutgoingZat > 0)
          ReviewActionAmount(
            action: ScreenCopy.send,
            amountZat: review.externalOutgoingZat,
          )
        else
          Text(
            ScreenCopy.transactionCount(review.members.length),
            style: Theme.of(context).textTheme.titleLarge,
          ),
        const SizedBox(height: HazeSpacing.md),
        if (review.intermediates.isNotEmpty) ...[
          const Text(ScreenCopy.linkedSequence),
          const SizedBox(height: HazeSpacing.sm),
        ],
        HazeFactRow(
          label: ScreenCopy.networkFee,
          valueChild: HazeAmountText(review.feeZat, style: HazeType.value),
        ),
        HazeFactRow(
          label: ScreenCopy.intentTotal,
          valueChild: HazeAmountText(
            review.totalLeavingZat,
            style: HazeType.value,
          ),
        ),
        if (addressSource != null)
          HazeFactRow(label: accountName.signingLabel, value: addressSource),
        if (review.externalOutgoingZat > 0)
          HazeFactRow(
            label: ScreenCopy.toRecipients,
            valueChild: HazeAmountText(
              review.externalOutgoingZat,
              style: HazeType.value,
            ),
          ),
        const SizedBox(height: HazeSpacing.md),
        ReviewResultBox(
          title: publicRecipient
              ? ScreenCopy.includesPublicRecipient
              : publicFunds
              ? ScreenCopy.includesPublicFunds
              : review.externalOutgoingZat == 0
              ? ScreenCopy.staysInWallet
              : crossPool
              ? ScreenCopy.shieldedRecipients
              : ScreenCopy.privatePayments,
          message: publicRecipient
              ? ScreenCopy.publicAmountsDetail
              : publicFunds
              ? ScreenCopy.transparentAmountsDetail
              : crossPool
              ? ScreenCopy.shieldedRecipientsCrossPoolDetail
              : null,
          caution: publicRecipient || publicFunds,
        ),
        const SizedBox(height: HazeSpacing.lg),
        for (final (index, member) in review.members.indexed)
          if (member.review.review.payments.isNotEmpty) ...[
            ReviewStepChips(count: review.members.length, ordinal: index),
            const SizedBox(height: HazeSpacing.sm),
            for (final (recipientIndex, payment)
                in member.review.review.payments.indexed) ...[
              KeyedSubtree(
                key: ValueKey('round-recipient-$index-$recipientIndex'),
                child: VerifiedRecipient(
                  output: VerifiedValueOutput(
                    ownership: VerifiedOutputOwnership.recipient,
                    amountZat: payment.amountZat,
                    poolLabel: _poolLabel(payment.pool),
                    address: payment.address,
                    memo: payment.memo == null
                        ? null
                        : VerifiedMemoFacts(
                            displayText: payment.memo!.displayText,
                            rawHex: payment.memo!.hex,
                          ),
                    ownershipNote:
                        payment.role == SpendOutputRole.ownedExternalPayment
                        ? ScreenCopy.addressBelongsTo(accountName.signingLabel)
                        : null,
                  ),
                  index: recipientIndex,
                  semanticIndex: memberPaymentOffsets[index] + recipientIndex,
                  count: member.review.review.payments.length,
                  compact: !showSigningAccount,
                  showAmountAndPool: true,
                ),
              ),
              const SizedBox(height: HazeSpacing.md),
            ],
          ],
        HazeDetailsRow(
          label: ScreenCopy.transactionDetails,
          reviewNavigation: true,
          leading: const VaultIcon(VaultGlyph.list),
          semanticsIdentifier: detailsSemanticsIdentifier,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showSigningAccount)
                ReviewSigningAccountFacts(
                  accountLabel: accountName.signingLabel,
                  networkLabel: _networkLabel(review.network),
                  isPassphraseWallet: isPassphraseWallet,
                ),
              for (final (index, member) in review.members.indexed) ...[
                ReviewStepChips(count: review.members.length, ordinal: index),
                SpendReviewDetails(
                  isPassphraseWallet: isPassphraseWallet,
                  review: member.review.review,
                  outputIndexOffset: memberOutputOffsets[index],
                  outputs: verifiedSpendOutputs(
                    member.review.review,
                    accountName,
                  ),
                ),
                const SizedBox(height: HazeSpacing.lg),
              ],
              if (review.intermediates.isNotEmpty)
                _RoundDependencies(review: review),
            ],
          ),
        ),
      ],
    );
  }
}

class _RoundDependencies extends StatelessWidget {
  const _RoundDependencies({required this.review});
  final NativeSigningRoundReview review;
  @override
  Widget build(BuildContext context) => HazeDetailsRow(
    label: ScreenCopy.linkedTransactionDetails,
    semanticsIdentifier: VaultSemanticIds.reviewLinkedTransactionDetails,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(ScreenCopy.linkedOutputsDetail),
        for (final item in review.intermediates) ...[
          HazeFactRow(
            label: ScreenCopy.fromTransaction(item.parentOrdinal + 1),
            value: _poolLabel(item.pool),
          ),
          HazeFactRow(
            label: ScreenCopy.outputOrdinal(item.actionIndex + 1),
            valueChild: HazeAmountText(item.valueZat, style: HazeType.value),
          ),
        ],
      ],
    ),
  );
}

class _VotingRoundReviewBody extends StatelessWidget {
  const _VotingRoundReviewBody({
    required this.review,
    required this.requestIndex,
    required this.requestCount,
    required this.accountName,
    this.isPassphraseWallet = false,
    required this.showSigningAccount,
    required this.detailsSemanticsIdentifier,
  });
  final NativeVotingRoundContent review;
  final int requestIndex, requestCount;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
  final bool showSigningAccount;
  final String? detailsSemanticsIdentifier;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ReviewActionAmount(
        action: ScreenCopy.delegate,
        amountZat: review.delegatedAmountZat,
      ),
      const SizedBox(height: HazeSpacing.lg),
      ReviewRoute(
        source: accountName.signingLabel,
        destinations: const [
          ReviewRouteNode(label: ScreenCopy.votingAuthority),
        ],
        voting: true,
      ),
      const SizedBox(height: HazeSpacing.md),
      const ReviewResultBox(title: ScreenCopy.noFundsSent),
      const SizedBox(height: HazeSpacing.md),
      if (showSigningAccount)
        ReviewSigningAccountFacts(
          accountLabel: accountName.signingLabel,
          networkLabel: _networkLabel(review.members.first.network),
          isPassphraseWallet: isPassphraseWallet,
        ),
      HazeRequestFactRow(
        label: ScreenCopy.round,
        value: review.roundName,
        valueFontWeight: FontWeight.w400,
      ),
      const Text(ScreenCopy.fromWalletApp),
      const SizedBox(height: HazeSpacing.sm),
      const Text(ScreenCopy.delegationRecipient),
      HazeChunkedValue(
        review.hotkeyAddress,
        semanticsLabel: ScreenCopy.delegationRecipientSemantics(
          review.hotkeyAddress,
        ),
      ),
      HazeDetailsRow(
        label: ScreenCopy.delegationDetails,
        semanticsIdentifier: detailsSemanticsIdentifier,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HazeFactRow(
              label: ScreenCopy.amountBeforeRounding,
              valueChild: HazeAmountText(
                review.rawAmountZat,
                style: HazeType.value,
              ),
            ),
            HazeRequestFactRow(
              label: ScreenCopy.snapshotHeight,
              value: review.snapshotHeight.toString(),
              valueFontWeight: FontWeight.w400,
            ),
            const Text(ScreenCopy.snapshotFromWallet),
            if (review.members.length > 1)
              for (final (index, member) in review.members.indexed)
                HazeFactRow(
                  label: ScreenCopy.qrPart(index + 1, review.members.length),
                  valueChild: HazeAmountText(
                    member.delegatedAmountZat,
                    style: HazeType.value,
                  ),
                ),
          ],
        ),
      ),
    ],
  );
}

/// Read-only presentation of normalized review facts, without signing authority.
class SpendReviewBody extends StatelessWidget {
  const SpendReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.isPassphraseWallet = false,
    this.showValueFlow = true,
    this.showResult = true,
    this.showFee = true,
    this.showDebit = true,
    this.showSigningAccount = true,
    this.actionOverride,
    this.detailsSemanticsIdentifier,
  });

  final SpendReview review;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
  final bool showValueFlow;
  final bool showResult, showFee, showDebit, showSigningAccount;
  final String? actionOverride;
  final String? detailsSemanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final activePoolBalances = review.poolBalances
        .where((balance) => balance.inputZat != 0 || balance.outputZat != 0)
        .toList(growable: false);
    final sourcePools = activePoolBalances
        .where((balance) => balance.inputZat != 0)
        .map((balance) => _poolLabel(balance.pool))
        .join(', ');
    final selectedInputZat =
        review.inputs
            .where(
              (input) =>
                  input.authorization == SpendInputAuthorization.required,
            )
            .fold<int>(0, (sum, input) => sum + input.valueZat) +
        review.transparentInputs.fold<int>(
          0,
          (sum, input) => sum + input.valueZat,
        );
    final migrationOutput = review.orchardToIronwoodOutput;
    final showsCrossPoolAmounts =
        activePoolBalances.where((balance) => balance.netZat != 0).length > 1;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (review.scope case final DependentSpendScope scope) ...[
            Text(
              ScreenCopy.stageAndPart(
                scope.stageIndex + 1,
                scope.partIndex + 1,
              ),
            ),
            const SizedBox(height: HazeSpacing.lg),
          ],
          if (showValueFlow) ...[
            VerifiedValueFlow(
              compact: !showSigningAccount,
              detailsSemanticsIdentifier: detailsSemanticsIdentifier,
              detailsContent: SpendReviewDetails(
                isPassphraseWallet: isPassphraseWallet,
                review: review,
                outputs: verifiedSpendOutputs(review, accountName),
                singleSendAccountLabel: isSingleSendDetailsReview(review)
                    ? accountName.signingLabel
                    : null,
              ),
              facts: VerifiedValueFlowFacts(
                source: VerifiedValueSource(
                  accountLabel: accountName.signingLabel,
                  selectedInputZat: selectedInputZat,
                  poolLabel: sourcePools.isEmpty ? null : sourcePools,
                  addressSourceLabel: _inputSourceSummary(
                    _realInputs(review),
                    hasTransparent: review.transparentInputs.isNotEmpty,
                  ),
                ),
                outputs: verifiedSpendOutputs(review, accountName),
                networkFeeZat: review.feeZat,
                externalDebitZat: showDebit ? review.externalDebitZat : null,
                showResult: showResult,
                showFee: showFee,
                crossPoolAmountsPublic: showsCrossPoolAmounts,
                action:
                    actionOverride ??
                    (migrationOutput != null
                        ? ScreenCopy.move
                        : review.payments.isNotEmpty
                        ? ScreenCopy.send
                        : review.transparentInputs.isNotEmpty
                        ? ScreenCopy.shield
                        : ScreenCopy.keep),
              ),
            ),
          ],
          if (showSigningAccount) ...[
            const SizedBox(height: HazeSpacing.lg),
            HazeSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ReviewSigningAccountFacts(
                    accountLabel: accountName.signingLabel,
                    networkLabel: _networkLabel(review.network),
                    isPassphraseWallet: isPassphraseWallet,
                  ),
                ],
              ),
            ),
            const SizedBox(height: HazeSpacing.lg),
          ],
        ],
      ),
    );
  }
}

Iterable<SpendInput> _realInputs(SpendReview review) => review.inputs.where(
  (input) => input.authorization == SpendInputAuthorization.required,
);

String _addressSourceLabel(SpendInputAddressSource source) => switch (source) {
  SpendInputAddressSource.standard => ScreenCopy.shieldedAddress,
  SpendInputAddressSource.oneTime => ScreenCopy.oneTimeAddress,
  SpendInputAddressSource.refund => ScreenCopy.oneTimeAddress,
};

String? _inputSourceSummary(
  Iterable<SpendInput> inputs, {
  required bool hasTransparent,
}) {
  final sources = inputs
      .map((input) => _addressSourceLabel(input.addressSource))
      .toSet();
  if (sources.every((source) => source == ScreenCopy.shieldedAddress)) {
    return null;
  }
  return sources.length == 1 && !hasTransparent
      ? sources.single
      : ScreenCopy.mixedAddresses;
}

String _poolLabel(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};

bool isSingleSendDetailsReview(SpendReview review) =>
    review.schemaVersion == 2 &&
    review.scope is SingleSpendScope &&
    review.payments.isNotEmpty;

bool isSingleSendRoundDetailsReview(NativeSigningRoundReview review) =>
    review.isPayment &&
    review.roundCount == 1 &&
    review.members.length == 1 &&
    review.intermediates.isEmpty &&
    review.members.single.review.review.scope is SingleSpendScope &&
    review.members.single.review.review.payments.isNotEmpty;

List<VerifiedValueOutput> verifiedSpendOutputs(
  SpendReview review,
  AccountDisplayName accountName,
) {
  final migrationOutput = review.orchardToIronwoodOutput;
  return [
    for (final payment in review.payments)
      VerifiedValueOutput(
        ownership: VerifiedOutputOwnership.recipient,
        role: payment.role,
        addressKind: payment.addressKind,
        amountZat: payment.amountZat,
        poolLabel: _poolLabel(payment.pool),
        address: payment.address,
        memo: payment.memo == null
            ? null
            : VerifiedMemoFacts(
                displayText: payment.memo!.displayText,
                rawHex: payment.memo!.hex,
              ),
        ownershipNote: payment.role == SpendOutputRole.ownedExternalPayment
            ? ScreenCopy.addressBelongsTo(accountName.signingLabel)
            : null,
      ),
    for (final output in review.internalOutputs)
      VerifiedValueOutput(
        ownership: VerifiedOutputOwnership.retained,
        role: output.role,
        addressKind: output.addressKind,
        isMoveTarget: identical(migrationOutput, output),
        amountZat: output.amountZat,
        poolLabel: _poolLabel(output.pool),
        address: output.address,
        memo: output.memo == null
            ? null
            : VerifiedMemoFacts(
                displayText: output.memo!.displayText,
                rawHex: output.memo!.hex,
              ),
      ),
  ];
}
