import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/native_signing_round_review.dart';
import '../data/spend_review.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';
import 'review_route.dart';
import 'task_components.dart';

class SigningRoundReviewBody extends StatelessWidget {
  const SigningRoundReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showSigningAccount = true,
  });
  final NativeSigningRoundReview review;
  final AccountDisplayName accountName;
  final bool showSigningAccount;
  @override
  Widget build(BuildContext context) {
    if (review.voting case final voting?) {
      return _VotingRoundReviewBody(
        review: voting,
        requestIndex: review.roundIndex,
        requestCount: review.roundCount,
        accountName: accountName,
        showSigningAccount: showSigningAccount,
      );
    }
    if (review.members.length == 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SpendReviewBody(
            review: review.members.single.review.review,
            accountName: accountName,
            showSigningAccount: showSigningAccount,
          ),
          if (review.intermediates.isNotEmpty)
            _RoundDependencies(review: review),
        ],
      );
    }
    final payments = [
      for (final member in review.members) ...member.review.review.payments,
    ];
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
    final linkedInThisRequest = review.intermediates.any(
      (item) =>
          item.parentOrdinal >= review.firstOrdinal &&
          item.parentOrdinal < review.endOrdinal,
    );
    // Dependent members can spend each other's outputs. Do not sum their inputs.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (review.externalOutgoingZat > 0)
          ReviewActionAmount(
            action: 'Send',
            amountZat: review.externalOutgoingZat,
          )
        else
          Text(
            '${review.members.length} transactions',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        const SizedBox(height: HazeSpacing.md),
        if (linkedInThisRequest) ...[
          const Text(
            'Linked transactions in this request are signed together.',
          ),
          const SizedBox(height: HazeSpacing.sm),
        ],
        HazeFactRow(
          label: 'Network fee',
          valueChild: HazeAmountText(review.feeZat, style: HazeType.value),
        ),
        HazeFactRow(
          label: 'Total leaving ${accountName.signingLabel}',
          valueChild: HazeAmountText(
            review.totalLeavingZat,
            style: HazeType.value,
          ),
        ),
        if (review.externalOutgoingZat > 0)
          HazeFactRow(
            label: 'To recipients',
            valueChild: HazeAmountText(
              review.externalOutgoingZat,
              style: HazeType.value,
            ),
          ),
        const SizedBox(height: HazeSpacing.md),
        ReviewResultBox(
          title: publicRecipient
              ? 'Includes a public recipient'
              : publicFunds
              ? 'Includes public funds'
              : review.externalOutgoingZat == 0
              ? 'Stays in your wallet'
              : crossPool
              ? 'Shielded recipients'
              : 'Private payments',
          message: publicRecipient
              ? 'Public amounts and addresses will be visible on the blockchain.'
              : publicFunds
              ? 'Transparent addresses and their amounts are public on the blockchain.'
              : review.externalOutgoingZat == 0
              ? (crossPool
                    ? 'Nothing is sent outside this account. Cross-pool amounts are public.'
                    : 'Nothing is sent outside this account. The network fee leaves your wallet.')
              : crossPool
              ? 'The recipients are shielded. Cross-pool amounts are public.'
              : 'Amount, sender and recipients stay shielded.',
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
                        ? 'This address belongs to ${accountName.signingLabel}'
                        : null,
                  ),
                  index: recipientIndex,
                  count: member.review.review.payments.length,
                  compact: !showSigningAccount,
                  showAmountAndPool: true,
                ),
              ),
              const SizedBox(height: HazeSpacing.md),
            ],
          ],
        HazeDetailsRow(
          label: 'Transaction details',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showSigningAccount)
                HazeFactRow(
                  label: 'Signing with',
                  value:
                      '${accountName.signingLabel} · ${_networkLabel(review.network)}',
                ),
              for (final (index, member) in review.members.indexed) ...[
                ReviewStepChips(count: review.members.length, ordinal: index),
                _RoundMemberDetails(review: member.review.review),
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
  const _RoundMemberDetails({required this.review});
  final SpendReview review;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _SupportAmount(label: 'Transaction fee', amount: review.feeZat),
      HazeFactRow(label: 'Expires at block', value: '${review.expiryHeight}'),
      Text(_requiredInputCount(review)),
      if (review.internalOutputs.isEmpty)
        const HazeFactRow(
          label: 'Back to you',
          valueChild: HazeAmountText(0, style: HazeType.value),
        ),
      for (final balance in review.poolBalances)
        if (balance.inputZat != 0 || balance.outputZat != 0) ...[
          _SupportAmount(
            label: '${_poolLabel(balance.pool)} inputs',
            amount: balance.inputZat,
          ),
          _SupportAmount(
            label: '${_poolLabel(balance.pool)} outputs',
            amount: balance.outputZat,
          ),
          _PoolNet(balance: balance),
        ],
      for (final (index, output) in review.internalOutputs.indexed) ...[
        _SupportAmount(
          label: 'Back to you ${index + 1} of ${review.internalOutputs.length}',
          amount: output.amountZat,
        ),
        HazeFactRow(label: 'Change pool', value: _poolLabel(output.pool)),
        const Text('Verified by this phone'),
        HazeChunkedValue(
          output.address,
          semanticsLabel: 'Full address, ${output.address}',
        ),
      ],
      for (final (index, output) in [
        ...review.payments,
        ...review.internalOutputs,
      ].indexed)
        if (output.memo case final memo?) ...[
          Text('Raw memo bytes · Output ${index + 1}'),
          HazeChunkedValue(
            memo.hex,
            semanticsLabel: 'Raw memo bytes, ${memo.hex}',
          ),
        ],
      if (review.scope case final DependentSpendScope scope) ...[
        HazeFactRow(
          label: 'Scheduled at block',
          value: '${scope.scheduledHeight}',
        ),
        HazeFactRow(label: 'Target block', value: '${scope.targetHeight}'),
        for (final (index, hash) in scope.parentEffectHashes.indexed)
          _HashFact(
            label: 'Parent transaction ${index + 1} effect hash',
            value: _hex(hash),
          ),
      ],
      const Text(
        'This offline signer cannot check the current chain height or whether inputs remain unspent.',
      ),
      _HashFact(label: 'Request digest', value: _hex(review.requestDigest)),
      _HashFact(label: 'Effect hash', value: _hex(review.effectHash)),
      _HashFact(
        label: 'Shielded signature hash',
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
    label: 'Linked transaction details',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'These verified outputs are used by another transaction in this operation.',
        ),
        for (final item in review.intermediates) ...[
          HazeFactRow(
            label: 'From transaction ${item.parentOrdinal + 1}',
            value: _poolLabel(item.pool),
          ),
          HazeFactRow(
            label: 'Output ${item.actionIndex + 1}',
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
  });
  final NativeVotingRoundContent review;
  final int requestIndex, requestCount;
  final AccountDisplayName accountName;
  final bool showSigningAccount;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ReviewActionAmount(
        action: 'Delegate',
        amountZat: review.delegatedAmountZat,
      ),
      if (requestCount > 1) ...[
        const SizedBox(height: HazeSpacing.sm),
        Text(
          requestIndex == 0
              ? 'This request covers the first portion of voting power.'
              : 'Continues the same delegation with the next portion of voting power.',
        ),
      ],
      const SizedBox(height: HazeSpacing.lg),
      ReviewRoute(
        source: accountName.signingLabel,
        destinations: const [ReviewRouteNode(label: 'Voting authority')],
        voting: true,
      ),
      const SizedBox(height: HazeSpacing.md),
      const ReviewResultBox(
        title: 'No funds are sent',
        message: 'Your ZEC stays in this account. Only voting power is delegated for this round.',
      ),
      const SizedBox(height: HazeSpacing.md),
      if (showSigningAccount)
        HazeFactRow(
          label: 'Signing with',
          value:
              '${accountName.signingLabel} · ${_networkLabel(review.members.first.network)}',
        ),
      HazeFactRow(label: 'Round', value: review.roundName),
      const Text('From your wallet app'),
      const SizedBox(height: HazeSpacing.sm),
      const Text('Delegation recipient'),
      HazeChunkedValue(
        review.hotkeyAddress,
        semanticsLabel: 'Delegation recipient, ${review.hotkeyAddress}',
      ),
      HazeDetailsRow(
        label: 'Delegation details',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HazeFactRow(
              label: 'Amount before rounding',
              valueChild: HazeAmountText(
                review.rawAmountZat,
                style: HazeType.value,
              ),
            ),
            HazeFactRow(
              label: 'Snapshot height',
              value: review.snapshotHeight.toString(),
            ),
            const Text('Snapshot and round name are from your wallet app.'),
            if (review.members.length > 1)
              for (final (index, member) in review.members.indexed)
                HazeFactRow(
                  label: 'Part ${index + 1} of ${review.members.length}',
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
  });

  final SpendReview review;
  final AccountDisplayName accountName;
  final bool showValueFlow;
  final bool showResult, showFee, showDebit, showSigningAccount;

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
            Text('Stage ${scope.stageIndex + 1} · Part ${scope.partIndex + 1}'),
            const SizedBox(height: HazeSpacing.lg),
          ],
          if (showValueFlow) ...[
            VerifiedValueFlow(
              compact: !showSigningAccount,
              supportDetails: _Section(
                children: [
                  if (!showFee)
                    _SupportAmount(
                      label: 'Transaction fee',
                      amount: review.feeZat,
                    ),
                  HazeFactRow(
                    label: 'Expires at block',
                    value: '${review.expiryHeight}',
                  ),
                  const Text(
                    'This offline signer cannot check the current chain height or whether inputs remain unspent.',
                  ),
                  if (review.scope case final DependentSpendScope scope) ...[
                    for (final (index, parent)
                        in scope.parentEffectHashes.indexed)
                      _HashFact(
                        label: 'Parent transaction ${index + 1} effect hash',
                        value: _hex(parent),
                      ),
                    HazeFactRow(
                      label: 'Scheduled at block',
                      value: '${scope.scheduledHeight}',
                    ),
                    HazeFactRow(
                      label: 'Target block',
                      value: '${scope.targetHeight}',
                    ),
                    const Text(
                      'The schedule is separate from the time available to review. Returning the response does not broadcast or complete the operation.',
                    ),
                  ],
                  const SizedBox(height: HazeSpacing.sm),
                  ExpansionTile(
                    key: const ValueKey('spend-funding-details'),
                    tilePadding: EdgeInsets.zero,
                    title: const Text('How this is funded'),
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(_requiredInputCount(review)),
                            for (final balance in activePoolBalances) ...[
                              _SupportAmount(
                                label: '${_poolLabel(balance.pool)} inputs',
                                amount: balance.inputZat,
                              ),
                              _SupportAmount(
                                label: '${_poolLabel(balance.pool)} outputs',
                                amount: balance.outputZat,
                              ),
                              _PoolNet(balance: balance),
                            ],
                            const Text(
                              'Pool net is inputs minus outputs. The sum of pool nets equals the verified network fee.',
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: HazeSpacing.sm),
                  _HashFact(
                    label: 'Request digest',
                    value: _hex(review.requestDigest),
                  ),
                  _HashFact(
                    label: 'Effect hash',
                    value: _hex(review.effectHash),
                  ),
                  _HashFact(
                    label: 'Shielded signature hash',
                    value: _hex(review.shieldedSighash),
                  ),
                ],
              ),
              facts: VerifiedValueFlowFacts(
                source: VerifiedValueSource(
                  accountLabel: accountName.signingLabel,
                  selectedInputZat: selectedInputZat,
                  poolLabel: sourcePools.isEmpty ? null : sourcePools,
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
                          ? 'This address belongs to ${accountName.signingLabel}'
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
                          ? 'Stays in ${accountName.signingLabel} · verified by this phone'
                          : 'Back to ${accountName.signingLabel} · verified by this phone',
                    ),
                ],
                networkFeeZat: review.feeZat,
                externalDebitZat: showDebit ? review.externalDebitZat : null,
                showResult: showResult,
                showFee: showFee,
                crossPoolAmountsPublic: showsCrossPoolAmounts,
                action: migrationOutput != null
                    ? 'Move'
                    : review.payments.isNotEmpty
                    ? 'Send'
                    : review.transparentInputs.isNotEmpty
                    ? 'Shield'
                    : 'Keep',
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
                    label: 'Signing with',
                    value:
                        '${accountName.signingLabel} · ${_networkLabel(review.network)}',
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
      1 => '${_poolLabel(balance.pool)} net out',
      -1 => '${_poolLabel(balance.pool)} net in',
      _ => '${_poolLabel(balance.pool)} net',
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
  return '$count ${count == 1 ? 'input' : 'inputs'}';
}

String _poolLabel(SpendPool pool) => switch (pool) {
  SpendPool.transparent => 'Transparent',
  SpendPool.sapling => 'Sapling',
  SpendPool.orchard => 'Orchard',
  SpendPool.ironwood => 'Ironwood',
};

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => 'Zcash mainnet',
  SpendNetwork.testnet => 'Zcash testnet',
};

String _hex(List<int> value) =>
    value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
