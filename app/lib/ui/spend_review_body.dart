import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/spend_review.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'review_memo_component.dart';
import 'review_presentation.dart';

/// Read-only presentation of normalized review facts, without signing authority.
///
/// The enclosing request owner supplies approval and cancellation. This widget
/// never creates a native owner, interprets host labels or extends a deadline.
class SpendReviewBody extends StatelessWidget {
  const SpendReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
  });

  final SpendReview review;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) {
    final payments = review.payments;
    final migrationOutput = review.orchardToIronwoodOutput;
    final activePoolBalances = review.poolBalances
        .where((balance) => balance.inputZat != 0 || balance.outputZat != 0)
        .toList(growable: false);
    final showsCrossPoolAmounts =
        activePoolBalances.where((balance) => balance.netZat != 0).length > 1;
    // Keep review facts separate when a scrolling ancestor accepts annotations.
    // Native accessibility must not receive one combined payment/change label.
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
                  'This response covers this transaction. Vizor coordinates the remaining steps.',
                ),
              ],
            ),
            const SizedBox(height: 24),
          ],
          if (migrationOutput != null)
            _Section(
              children: [
                _Amount(
                  label: 'Amount',
                  amount: migrationOutput.amountZat,
                  headline: true,
                ),
                _Amount(label: 'Fees', amount: review.feeZat),
              ],
            )
          else if (payments.length == 1)
            _Payment(
              key: const ValueKey('spend-payment-0'),
              output: payments.single,
              feeZat: review.feeZat,
            )
          else if (payments.isNotEmpty) ...[
            _Section(
              children: [
                _Amount(label: 'Amount', amount: review.externalPaymentZat),
                _Amount(label: 'Tx fee', amount: review.feeZat),
              ],
            ),
            for (final (index, payment) in payments.indexed) ...[
              const SizedBox(height: 24),
              _Section(
                title: 'Recipient ${index + 1} of ${payments.length}',
                children: [
                  _Payment(
                    key: ValueKey('spend-payment-$index'),
                    output: payment,
                  ),
                ],
              ),
            ],
          ] else
            _Section(
              title: 'Within this account',
              children: [
                const Text('No payment leaves this account.'),
                _Amount(label: 'Tx fee', amount: review.feeZat),
              ],
            ),
          const SizedBox(height: 32),
          _Section(
            title: 'Only on Vizor Vault',
            children: [
              if (review.internalOutputs.isEmpty)
                const Text('No change returned')
              else
                for (final (index, output)
                    in review.internalOutputs.indexed) ...[
                  if (migrationOutput == null)
                    _Amount(
                      label: review.internalOutputs.length == 1
                          ? 'Change'
                          : 'Change ${index + 1} of ${review.internalOutputs.length}',
                      amount: output.amountZat,
                    ),
                  Text(
                    payments.isEmpty
                        ? 'Belongs to Account 0 · verified by this phone'
                        : 'Back to Account 0 · verified by this phone',
                  ),
                  Text(_poolLabel(output.pool)),
                  ExpansionTile(
                    internalAddSemanticForOnTap: true,
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Full address'),
                    children: [
                      HazeChunkedValue(output.address),
                      if (output.memo case final memo?)
                        ReviewMemoComponent(memo: memo),
                    ],
                  ),
                ],
              _Amount(
                key: const ValueKey('spend-external-debit'),
                label: 'Total leaving Account 0',
                amount: review.externalDebitZat,
              ),
              const Text(
                'Includes the Tx fee; excludes payments back to this account.',
              ),
              _Fact(
                label: 'Signing with',
                value:
                    '${accountName.signingLabel} · ${_networkLabel(review.network)}',
              ),
              if (activePoolBalances.length > 1) ...[
                _Fact(
                  label: 'Input pools',
                  value: activePoolBalances
                      .where((balance) => balance.inputZat != 0)
                      .map((balance) => _poolLabel(balance.pool))
                      .join(', '),
                ),
                _Fact(
                  label: 'Output pools',
                  value: activePoolBalances
                      .where((balance) => balance.outputZat != 0)
                      .map((balance) => _poolLabel(balance.pool))
                      .join(', '),
                ),
              ],
              if (showsCrossPoolAmounts)
                const Text('Cross-pool amounts are public.'),
            ],
          ),
          const SizedBox(height: 24),
          _Section(
            title: 'Request details',
            children: [
              _Fact(label: 'Expires at block', value: '${review.expiryHeight}'),
              const Text(
                'This offline signer cannot check the current chain height or whether inputs remain unspent.',
              ),
              if (review.scope case final DependentSpendScope scope) ...[
                _Fact(
                  label: 'Scheduled at block',
                  value: '${scope.scheduledHeight}',
                ),
                _Fact(label: 'Target block', value: '${scope.targetHeight}'),
                const Text(
                  'The schedule is separate from the time available to review. Returning the response does not broadcast or complete the operation.',
                ),
              ],
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('How this is funded'),
                children: [
                  Text(_requiredInputCount(review)),
                  for (final balance in activePoolBalances) ...[
                    _Amount(
                      label: '${_poolLabel(balance.pool)} inputs',
                      amount: balance.inputZat,
                    ),
                    _Amount(
                      label: '${_poolLabel(balance.pool)} outputs',
                      amount: balance.outputZat,
                    ),
                    _PoolNet(balance: balance),
                  ],
                  const Text(
                    'Pool net is inputs minus outputs. The sum of pool nets equals the verified Tx fee.',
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

class _Payment extends StatelessWidget {
  const _Payment({super.key, required this.output, this.feeZat});
  final SpendOutput output;
  final int? feeZat;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Amount(label: 'Amount', amount: output.amountZat, headline: true),
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(child: Icon(Icons.arrow_downward)),
      ),
      const Text('To'),
      Text(
        _addressLabel(output.addressKind),
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      if (output.role == SpendOutputRole.ownedExternalPayment)
        const Text('This address belongs to Account 0'),
      Text(compactReviewAddress(output.address)),
      const SizedBox(height: 12),
      _Section(
        children: [
          const Text('Full address'),
          HazeChunkedValue(output.address),
          Text('Output pool · ${_poolLabel(output.pool)}'),
          if (output.pool == SpendPool.transparent)
            const Text('This output is public on the blockchain.'),
          const Text('Compare every group with Full address in Vizor.'),
        ],
      ),
      if (output.memo case final memo?) ...[
        const SizedBox(height: 16),
        ReviewMemoComponent(memo: memo),
      ],
      if (feeZat case final fee?) ...[
        const SizedBox(height: 16),
        _Amount(label: 'Tx fee', amount: fee),
      ],
    ],
  );
}

class _Amount extends StatelessWidget {
  const _Amount({
    super.key,
    required this.label,
    required this.amount,
    this.headline = false,
  });
  final String label;
  final int amount;
  final bool headline;

  @override
  Widget build(BuildContext context) {
    final text = formatReviewZecAmount(amount);
    final parts = text.split('.');
    final largeText = MediaQuery.textScalerOf(context).scale(16) >= 24;
    final style = headline
        ? (largeText
              ? Theme.of(context).textTheme.headlineSmall
              : HazeType.amount)
        : Theme.of(context).textTheme.bodyLarge;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          Semantics(
            label: '$text ZEC',
            excludeSemantics: true,
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(parts.first, style: style, softWrap: false),
                if (parts.length == 2)
                  Text('.${parts.last}', style: style, softWrap: false),
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Text(
                    'ZEC',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [Text(label), Text(value)],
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
    return _Fact(
      label: label,
      value: '$sign${formatReviewZecAmount(net.abs())} ZEC',
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({this.title, required this.children});
  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (title case final heading?) ...[
        Semantics(
          header: true,
          child: Text(heading, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: 12),
      ],
      Material(
        color: context.groupedSurface,
        borderRadius: BorderRadius.circular(HazeRadii.surface),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    ],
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

String _addressLabel(SpendAddressKind kind) => switch (kind) {
  SpendAddressKind.unified || SpendAddressKind.sapling => 'Shielded address',
  SpendAddressKind.transparent => 'Transparent address',
  SpendAddressKind.tex => 'TEX address',
};

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => 'Zcash mainnet',
  SpendNetwork.testnet => 'Zcash testnet',
};
