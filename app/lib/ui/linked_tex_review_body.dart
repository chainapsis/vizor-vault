import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/linked_tex_review.dart';
import '../data/spend_review.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';

/// Read-only presentation of one native-validated linked TEX payment pair.
class LinkedTexReviewBody extends StatelessWidget {
  const LinkedTexReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
  });

  final LinkedTexReview review;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VerifiedValueFlow(
          facts: VerifiedValueFlowFacts(
            source: VerifiedValueSource(
              accountLabel: accountName.signingLabel,
              selectedInputZat: review.fundingInputZat,
              poolLabel: 'Ironwood',
            ),
            outputs: [
              VerifiedValueOutput(
                ownership: VerifiedOutputOwnership.recipient,
                amountZat: review.recipientValueZat,
                poolLabel: 'Transparent',
                address: review.recipientTexAddress,
                visibilityNote: 'This recipient is public',
              ),
              if (review.shieldedChangeZat > 0)
                VerifiedValueOutput(
                  ownership: VerifiedOutputOwnership.retained,
                  amountZat: review.shieldedChangeZat,
                  poolLabel: 'Ironwood',
                  ownershipNote:
                      'Back to ${accountName.signingLabel} · verified by this phone',
                ),
            ],
            networkFeeZat: review.totalFeeZat,
          ),
        ),
        const SizedBox(height: HazeSpacing.lg),
        HazeSurface(
          child: HazeFactRow(
            label: 'Signing with',
            value:
                '${accountName.signingLabel} · ${_networkLabel(review.network)}',
          ),
        ),
        const SizedBox(height: HazeSpacing.lg),
        ExpansionTile(
          key: const ValueKey('linked-tex-support-details'),
          internalAddSemanticForOnTap: true,
          tilePadding: EdgeInsets.zero,
          title: const Text('Details for support'),
          children: [
            _Section(
              title: 'Two linked transactions',
              children: [
                const Text(
                  'The payment spends the temporary output created by the funding transaction. Both must stay together.',
                ),
                const SizedBox(height: HazeSpacing.md),
                _Step(
                  number: 1,
                  title: 'Fund temporary address',
                  children: [
                    _Amount(
                      label: 'Selected Ironwood input',
                      amount: review.fundingInputZat,
                    ),
                    _Amount(
                      label: 'Temporary output',
                      amount: review.ephemeralValueZat,
                    ),
                    _Amount(label: 'Funding fee', amount: review.fundingFeeZat),
                  ],
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: HazeSpacing.sm),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Icon(Icons.arrow_downward_rounded, size: 20),
                  ),
                ),
                _Step(
                  number: 2,
                  title: 'Pay TEX recipient',
                  children: [
                    _Amount(
                      label: 'Temporary input',
                      amount: review.ephemeralValueZat,
                    ),
                    _Amount(label: 'Payment fee', amount: review.paymentFeeZat),
                  ],
                ),
                const SizedBox(height: HazeSpacing.md),
                HazeFactRow(
                  label: 'Expires at block',
                  value: '${review.expiryHeight}',
                ),
                const Text(
                  'This phone cannot check the current chain height or whether the funding input remains unspent.',
                ),
              ],
            ),
          ],
        ),
      ],
    ),
  );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => HazeSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: HazeSpacing.md),
        ...children,
      ],
    ),
  );
}

class _Step extends StatelessWidget {
  const _Step({
    required this.number,
    required this.title,
    required this.children,
  });
  final int number;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: BorderDirectional(
        start: BorderSide(color: Theme.of(context).dividerColor, width: 2),
      ),
    ),
    child: Padding(
      padding: const EdgeInsetsDirectional.only(start: HazeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$number. $title',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: HazeSpacing.sm),
          ...children,
        ],
      ),
    ),
  );
}

class _Amount extends StatelessWidget {
  const _Amount({required this.label, required this.amount});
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

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => 'Zcash mainnet',
  SpendNetwork.testnet => 'Zcash testnet',
};
