import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/native_signing_round_review.dart';
import '../data/spend_review.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';

class SigningRoundReviewBody extends StatelessWidget {
  const SigningRoundReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showAggregate = true,
  });

  final NativeSigningRoundReview review;
  final AccountDisplayName accountName;
  final bool showAggregate;

  @override
  Widget build(BuildContext context) {
    if (review.voting case final voting?) {
      return _VotingRoundReviewBody(review: voting, accountName: accountName);
    }
    if (review.members.length == 1) {
      return SpendReviewBody(
        review: review.members.single.review.review,
        accountName: accountName,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showAggregate) ...[
          HazeSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HazeFactRow(
                  label: 'Total leaving ${accountName.signingLabel}',
                  valueChild: HazeAmountText(review.totalLeavingZat),
                ),
                HazeFactRow(
                  label: 'External outgoing',
                  valueChild: HazeAmountText(review.externalOutgoingZat),
                ),
                HazeFactRow(
                  label: 'Network fees',
                  valueChild: HazeAmountText(review.feeZat),
                ),
              ],
            ),
          ),
          const SizedBox(height: HazeSpacing.lg),
        ],
        for (final member in review.members) ...[
          _SigningRoundMemberIntent(
            ordinal: member.globalOrdinal,
            review: member.review.review,
            accountName: accountName,
          ),
          ExpansionTile(
            key: ValueKey('signing-round-member-${member.globalOrdinal}'),
            tilePadding: EdgeInsets.zero,
            title: Text('Transaction ${member.globalOrdinal + 1} details'),
            children: [
              SpendReviewBody(
                review: member.review.review,
                accountName: accountName,
                showValueFlow: false,
              ),
            ],
          ),
          const SizedBox(height: HazeSpacing.md),
        ],
      ],
    );
  }
}

class _VotingRoundReviewBody extends StatelessWidget {
  const _VotingRoundReviewBody({
    required this.review,
    required this.accountName,
  });

  final NativeVotingRoundContent review;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HazeSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HazeFactRow(
              label: 'Delegated voting power',
              valueChild: HazeAmountText(review.delegatedAmountZat),
            ),
            HazeFactRow(label: 'Round', value: review.roundName),
            const Text('From your wallet app'),
            const SizedBox(height: HazeSpacing.sm),
            const Text('No funds are sent'),
            const SizedBox(height: HazeSpacing.sm),
            HazeFactRow(
              label: 'Signing account',
              value: accountName.signingLabel,
            ),
          ],
        ),
      ),
      const SizedBox(height: HazeSpacing.md),
      ExpansionTile(
        key: const ValueKey('voting-round-details'),
        tilePadding: EdgeInsets.zero,
        title: const Text('Voting details'),
        children: [
          HazeFactRow(
            label: 'Amount before rounding',
            valueChild: HazeAmountText(review.rawAmountZat),
          ),
          HazeFactRow(
            label: 'Snapshot height',
            value: review.snapshotHeight.toString(),
          ),
          const Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text('Snapshot and round name are from your wallet app.'),
          ),
          const SizedBox(height: HazeSpacing.md),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              'Delegation recipient',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          const SizedBox(height: HazeSpacing.xxs),
          HazeChunkedValue(
            review.hotkeyAddress,
            semanticsLabel: 'Delegation recipient, ${review.hotkeyAddress}',
          ),
          if (review.members.length > 1) ...[
            const SizedBox(height: HazeSpacing.md),
            for (final (index, member) in review.members.indexed)
              HazeFactRow(
                label: 'Part ${index + 1} of ${review.members.length}',
                valueChild: HazeAmountText(member.delegatedAmountZat),
              ),
          ],
        ],
      ),
    ],
  );
}

class _SigningRoundMemberIntent extends StatelessWidget {
  const _SigningRoundMemberIntent({
    required this.ordinal,
    required this.review,
    required this.accountName,
  });

  final int ordinal;
  final SpendReview review;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) => HazeSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Transaction ${ordinal + 1}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: HazeSpacing.md),
        for (final (index, payment) in review.payments.indexed) ...[
          HazeFactRow(
            label: review.payments.length == 1
                ? 'To recipient'
                : 'Recipient ${index + 1} of ${review.payments.length}',
            valueChild: HazeAmountText(payment.amountZat),
          ),
          HazeFactRow(
            label: 'Recipient output',
            value: _poolLabel(payment.pool),
          ),
          if (payment.role == SpendOutputRole.ownedExternalPayment)
            Text('This address belongs to ${accountName.signingLabel}'),
          const SizedBox(height: HazeSpacing.sm),
          Text('Full address', style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: HazeSpacing.xxs),
          HazeChunkedValue(
            payment.address,
            semanticsLabel: 'Full address, ${payment.address}',
          ),
          if (payment.memo case final memo?) ...[
            const SizedBox(height: HazeSpacing.sm),
            Text('Message', style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: HazeSpacing.xxs),
            Text(memo.displayText, textDirection: TextDirection.ltr),
            ExpansionTile(
              key: ValueKey('signing-round-member-$ordinal-memo-bytes-$index'),
              tilePadding: EdgeInsets.zero,
              title: const Text('Inspect memo bytes'),
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: HazeChunkedValue(
                    memo.hex,
                    style: HazeType.value,
                    semanticsLabel: 'Raw memo bytes, ${memo.hex}',
                  ),
                ),
              ],
            ),
          ],
          if (index != review.payments.length - 1)
            const SizedBox(height: HazeSpacing.lg),
        ],
      ],
    ),
  );
}

/// Read-only presentation of normalized review facts, without signing authority.
class SpendReviewBody extends StatelessWidget {
  const SpendReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showValueFlow = true,
  });

  final SpendReview review;
  final AccountDisplayName accountName;
  final bool showValueFlow;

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
            _Section(
              title: 'Dependent transaction',
              children: [
                Text(
                  'Stage ${scope.stageIndex + 1} · Part ${scope.partIndex + 1}',
                ),
                const Text(
                  'This response covers this transaction. Your wallet app coordinates the remaining steps.',
                ),
              ],
            ),
            const SizedBox(height: HazeSpacing.lg),
          ],
          if (showValueFlow) ...[
            VerifiedValueFlow(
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
                      visibilityNote: payment.pool == SpendPool.transparent
                          ? 'This output is public on the blockchain.'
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
                      label: migrationOutput == output
                          ? 'Migration output'
                          : null,
                      ownershipNote: migrationOutput == output
                          ? 'Stays in ${accountName.signingLabel} · verified by this phone'
                          : 'Back to ${accountName.signingLabel} · verified by this phone',
                    ),
                ],
                networkFeeZat: review.feeZat,
              ),
            ),
            const SizedBox(height: HazeSpacing.lg),
          ],
          HazeSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HazeFactRow(
                  label: 'Signing with',
                  value:
                      '${accountName.signingLabel} · ${_networkLabel(review.network)}',
                ),
                if (showsCrossPoolAmounts) ...[
                  const SizedBox(height: HazeSpacing.sm),
                  const Text('Cross-pool amounts are public.'),
                ],
              ],
            ),
          ),
          const SizedBox(height: HazeSpacing.lg),
          ExpansionTile(
            key: const ValueKey('spend-support-details'),
            internalAddSemanticForOnTap: true,
            tilePadding: EdgeInsets.zero,
            title: const Text('Details for support'),
            children: [
              _Section(
                children: [
                  HazeFactRow(
                    label: 'Expires at block',
                    value: '${review.expiryHeight}',
                  ),
                  const Text(
                    'This offline signer cannot check the current chain height or whether inputs remain unspent.',
                  ),
                  if (review.scope case final DependentSpendScope scope) ...[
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
            ],
          ),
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
  const _Section({this.title, required this.children});
  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => HazeSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final heading?) ...[
          Semantics(
            header: true,
            child: Text(
              heading,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: HazeSpacing.md),
        ],
        ...children,
      ],
    ),
  );
}

String _requiredInputCount(SpendReview review) {
  final count = review.inputs
      .where((input) => input.authorization == SpendInputAuthorization.required)
      .length;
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
