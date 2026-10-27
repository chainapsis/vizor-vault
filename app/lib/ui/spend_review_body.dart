import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/native_signing_round_review.dart';
import '../data/spend_review.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';
import 'review_route.dart';
import 'task_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';

class SigningRoundReviewBody extends StatelessWidget {
  const SigningRoundReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });
  final NativeSigningRoundReview review;
  final AccountDisplayName accountName;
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
    var paymentOffset = 0;
    for (final member in review.members) {
      memberPaymentOffsets.add(paymentOffset);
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
          label: ScreenCopy.totalLeaving(accountName.signingLabel),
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
          semanticsIdentifier: detailsSemanticsIdentifier,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showSigningAccount)
                HazeFactRow(
                  label: ScreenCopy.signingWith,
                  value: ScreenCopy.accountAndNetwork(
                    accountName.signingLabel,
                    _networkLabel(review.network),
                  ),
                ),
              for (final (index, member) in review.members.indexed) ...[
                ReviewStepChips(count: review.members.length, ordinal: index),
                _RoundMemberDetails(
                  review: member.review.review,
                  showInputSources: addressSource != null,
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

class _RoundMemberDetails extends StatelessWidget {
  const _RoundMemberDetails({
    required this.review,
    this.showInputSources = false,
  });
  final SpendReview review;
  final bool showInputSources;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _SupportAmount(label: ScreenCopy.transactionFee, amount: review.feeZat),
      HazeFactRow(
        label: ScreenCopy.expiresAtBlock,
        value: '${review.expiryHeight}',
      ),
      Text(_requiredInputCount(review)),
      _InputSourceRows(review: review, showStandard: showInputSources),
      if (review.internalOutputs.isEmpty)
        const HazeFactRow(
          label: ScreenCopy.backToYou,
          valueChild: HazeAmountText(0, style: HazeType.value),
        ),
      for (final balance in review.poolBalances)
        if (balance.inputZat != 0 || balance.outputZat != 0) ...[
          _SupportAmount(
            label: ScreenCopy.poolInputs(_poolLabel(balance.pool)),
            amount: balance.inputZat,
          ),
          _SupportAmount(
            label: ScreenCopy.poolOutputs(_poolLabel(balance.pool)),
            amount: balance.outputZat,
          ),
          _PoolNet(balance: balance),
        ],
      for (final (index, output) in review.internalOutputs.indexed) ...[
        _SupportAmount(
          label: ScreenCopy.backToYouOf(
            index + 1,
            review.internalOutputs.length,
          ),
          amount: output.amountZat,
        ),
        HazeFactRow(
          label: ScreenCopy.changePool,
          value: _poolLabel(output.pool),
        ),
        const Text(ScreenCopy.verifiedByPhone),
        HazeChunkedValue(
          output.address,
          semanticsLabel: ScreenCopy.fullAddress(output.address),
        ),
      ],
      for (final (index, output) in [
        ...review.payments,
        ...review.internalOutputs,
      ].indexed)
        if (output.memo case final memo?) ...[
          Text(ScreenCopy.rawMemoOutput(index + 1)),
          ReviewMemoBytes(rawHex: memo.hex),
        ],
      if (review.scope case final DependentSpendScope scope) ...[
        HazeFactRow(
          label: ScreenCopy.scheduledAtBlock,
          value: '${scope.scheduledHeight}',
        ),
        HazeFactRow(
          label: ScreenCopy.targetBlock,
          value: '${scope.targetHeight}',
        ),
        for (final (index, hash) in scope.parentEffectHashes.indexed)
          _HashFact(
            label: ScreenCopy.parentEffectHash(index + 1),
            value: _hex(hash),
          ),
      ],
      const Text(ScreenCopy.offlineChainLimit),
      _HashFact(
        label: ScreenCopy.requestDigest,
        value: _hex(review.requestDigest),
      ),
      _HashFact(label: ScreenCopy.effectHash, value: _hex(review.effectHash)),
      _HashFact(
        label: ScreenCopy.shieldedSignatureHash,
        value: _hex(review.shieldedSighash),
      ),
    ],
  );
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
    required this.showSigningAccount,
    required this.detailsSemanticsIdentifier,
  });
  final NativeVotingRoundContent review;
  final int requestIndex, requestCount;
  final AccountDisplayName accountName;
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
        HazeFactRow(
          label: ScreenCopy.signingWith,
          value: ScreenCopy.accountAndNetwork(
            accountName.signingLabel,
            _networkLabel(review.members.first.network),
          ),
        ),
      HazeFactRow(label: ScreenCopy.round, value: review.roundName),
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
            HazeFactRow(
              label: ScreenCopy.snapshotHeight,
              value: review.snapshotHeight.toString(),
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
              supportDetails: _Section(
                children: [
                  if (!showFee)
                    _SupportAmount(
                      label: ScreenCopy.transactionFee,
                      amount: review.feeZat,
                    ),
                  HazeFactRow(
                    label: ScreenCopy.expiresAtBlock,
                    value: '${review.expiryHeight}',
                  ),
                  const Text(ScreenCopy.offlineChainLimit),
                  if (review.scope case final DependentSpendScope scope) ...[
                    for (final (index, parent)
                        in scope.parentEffectHashes.indexed)
                      _HashFact(
                        label: ScreenCopy.parentEffectHash(index + 1),
                        value: _hex(parent),
                      ),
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
                  const SizedBox(height: HazeSpacing.sm),
                  VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.reviewFundingDetails,
                    child: ExpansionTile(
                      key: const ValueKey('spend-funding-details'),
                      tilePadding: EdgeInsets.zero,
                      title: const Text(ScreenCopy.howFunded),
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(_requiredInputCount(review)),
                              _InputSourceRows(review: review),
                              for (final balance in activePoolBalances) ...[
                                _SupportAmount(
                                  label: ScreenCopy.poolInputs(
                                    _poolLabel(balance.pool),
                                  ),
                                  amount: balance.inputZat,
                                ),
                                _SupportAmount(
                                  label: ScreenCopy.poolOutputs(
                                    _poolLabel(balance.pool),
                                  ),
                                  amount: balance.outputZat,
                                ),
                                _PoolNet(balance: balance),
                              ],
                              const Text(ScreenCopy.poolNetDetail),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  _HashFact(
                    label: ScreenCopy.requestDigest,
                    value: _hex(review.requestDigest),
                  ),
                  _HashFact(
                    label: ScreenCopy.effectHash,
                    value: _hex(review.effectHash),
                  ),
                  _HashFact(
                    label: ScreenCopy.shieldedSignatureHash,
                    value: _hex(review.shieldedSighash),
                  ),
                ],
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
                outputs: [
                  for (final payment in review.payments)
                    VerifiedValueOutput(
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
                          ? ScreenCopy.addressBelongsTo(
                              accountName.signingLabel,
                            )
                          : null,
                    ),
                  for (final output in review.internalOutputs)
                    VerifiedValueOutput(
                      ownership: VerifiedOutputOwnership.retained,
                      amountZat: output.amountZat,
                      poolLabel: _poolLabel(output.pool),
                      address: output.address,
                      memo: output.memo == null
                          ? null
                          : VerifiedMemoFacts(
                              displayText: output.memo!.displayText,
                              rawHex: output.memo!.hex,
                            ),
                      ownershipNote: migrationOutput == output
                          ? ScreenCopy.staysInAccountVerified(
                              accountName.signingLabel,
                            )
                          : ScreenCopy.backToAccountVerified(
                              accountName.signingLabel,
                            ),
                    ),
                ],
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
                  HazeFactRow(
                    label: ScreenCopy.signingWith,
                    value: ScreenCopy.accountAndNetwork(
                      accountName.signingLabel,
                      _networkLabel(review.network),
                    ),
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
  SpendInputAddressSource.standard => ScreenCopy.standardAddress,
  SpendInputAddressSource.oneTime => ScreenCopy.oneTimeAddress,
  SpendInputAddressSource.refund => ScreenCopy.refundAddress,
};

String? _inputSourceSummary(
  Iterable<SpendInput> inputs, {
  required bool hasTransparent,
}) {
  final sources = inputs.map((input) => input.addressSource).toSet();
  if (!sources.any((source) => source != SpendInputAddressSource.standard)) {
    return null;
  }
  return sources.length == 1 && !hasTransparent
      ? _addressSourceLabel(sources.single)
      : ScreenCopy.mixedAddresses;
}

class _InputSourceRows extends StatelessWidget {
  const _InputSourceRows({required this.review, this.showStandard = false});
  final SpendReview review;
  final bool showStandard;
  @override
  Widget build(BuildContext context) {
    final inputs = _realInputs(review).toList(growable: false);
    if (!showStandard &&
        !inputs.any(
          (input) => input.addressSource != SpendInputAddressSource.standard,
        )) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, input) in inputs.indexed)
          _SupportAmount(
            label: ScreenCopy.inputAddressSource(
              index + 1,
              _poolLabel(input.pool),
              _addressSourceLabel(input.addressSource),
            ),
            amount: input.valueZat,
          ),
      ],
    );
  }
}

class _HashFact extends StatelessWidget {
  const _HashFact({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: HazeSpacing.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: HazeSpacing.xxs),
        HazeChunkedValue(value),
      ],
    ),
  );
}

class _SupportAmount extends StatelessWidget {
  const _SupportAmount({required this.label, required this.amount});
  final String label;
  final int amount;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: HazeSpacing.xxs),
    child: HazeFactRow(
      label: label,
      valueChild: HazeAmountText(amount, style: HazeType.value),
    ),
  );
}

class _PoolNet extends StatelessWidget {
  const _PoolNet({required this.balance});
  final SpendPoolBalance balance;

  @override
  Widget build(BuildContext context) {
    final net = balance.netZat;
    final label = switch (net.sign) {
      1 => ScreenCopy.poolNetOut(_poolLabel(balance.pool)),
      -1 => ScreenCopy.poolNetIn(_poolLabel(balance.pool)),
      _ => ScreenCopy.poolNet(_poolLabel(balance.pool)),
    };
    final sign = switch (net.sign) {
      1 => '+',
      -1 => '−',
      _ => '',
    };
    return HazeFactRow(
      label: label,
      valueChild: HazeAmountText(net.abs(), sign: sign, style: HazeType.value),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => HazeSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [...children],
    ),
  );
}

String _requiredInputCount(SpendReview review) {
  final count =
      review.inputs
          .where(
            (input) => input.authorization == SpendInputAuthorization.required,
          )
          .length +
      review.transparentInputs.length;
  return ScreenCopy.inputCount(count);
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

String _hex(List<int> value) =>
    value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
