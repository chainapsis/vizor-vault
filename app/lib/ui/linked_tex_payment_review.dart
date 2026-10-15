import 'package:flutter/material.dart';

import '../data/review.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

class LinkedTexPaymentReview extends StatelessWidget {
  const LinkedTexPaymentReview({super.key, required this.review});
  final LinkedTexReview review;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Zcash testnet', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: HazeSpacing.sm),
        const HazeScopeLine(
          labels: ['2 linked transactions', 'Ironwood to transparent'],
        ),
        const SizedBox(height: HazeSpacing.lg),
        const HazeNotice(
          tone: HazeNoticeTone.caution,
          title: 'This payment is public',
          body: 'TEX payments use transparent outputs. The recipient and amounts are visible on-chain.',
          icon: Icons.public_outlined,
        ),
        const SizedBox(height: HazeSpacing.lg),
        Text(
          'One payment, two transactions',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: HazeSpacing.sm),
        const Text(
          'Vizor sends the funding transaction first, then the payment. This approval covers both.',
        ),
        const SizedBox(height: HazeSpacing.lg),
        _LinkedStep(
          title: '1. Fund temporary address',
          children: [
            _LinkedAmount(
              label: 'Ironwood input',
              amount: review.fundingInputZat,
            ),
            _LinkedAmount(
              label: 'Temporary output',
              amount: review.ephemeralValueZat,
            ),
            _LinkedAmount(label: 'Funding fee', amount: review.fundingFeeZat),
            _LinkedAmount(
              label: 'Shielded change',
              amount: review.shieldedChangeZat,
            ),
          ],
        ),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: HazeSpacing.sm),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Icon(Icons.arrow_downward, size: 20),
          ),
        ),
        _LinkedStep(
          title: '2. Pay TEX recipient',
          children: [
            _LinkedAmount(
              label: 'Temporary input',
              amount: review.ephemeralValueZat,
            ),
            _LinkedAmount(
              label: 'Recipient receives',
              amount: review.recipientValueZat,
            ),
            _LinkedAmount(label: 'Payment fee', amount: review.paymentFeeZat),
            const SizedBox(height: HazeSpacing.sm),
            _LinkedValue(
              label: 'TEX recipient',
              value: review.recipientTexAddress,
              isAddress: true,
            ),
          ],
        ),
        const SizedBox(height: HazeSpacing.lg),
        _LinkedAmount(
          label: 'Combined network fees',
          amount: review.totalFeeZat,
        ),
        _LinkedAmount(
          label: 'Total leaving Account\u00A00',
          amount: review.totalDebitZat,
        ),
        const SizedBox(height: HazeSpacing.lg),
        ExpansionTile(
          title: const Text('Technical bindings'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.md),
          children: [
            _LinkedValue(label: 'Network', value: 'Zcash testnet'),
            _LinkedValue(
              label: 'Expiry height',
              value: '${review.expiryHeight}',
            ),
            _LinkedValue(
              label: 'Temporary address index',
              value: '${review.ephemeralIndex}',
            ),
            _LinkedValue(
              label: 'Account commitment',
              value: review.accountCommitmentHex,
            ),
            _LinkedValue(label: 'Linked digest', value: review.linkedDigest),
            _LinkedValue(label: 'Review hash', value: review.reviewHash),
          ],
        ),
      ],
    ),
  );
}

class _LinkedStep extends StatelessWidget {
  const _LinkedStep({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => HazeSurface(
    padding: const EdgeInsets.all(HazeSpacing.md),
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

class _LinkedAmount extends StatelessWidget {
  const _LinkedAmount({required this.label, required this.amount});
  final String label;
  final int amount;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label, ${formatZat(amount)}',
    excludeSemantics: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: HazeSpacing.xxs),
      child: HazeFactRow(
        label: label,
        labelStyle: Theme.of(context).textTheme.bodyMedium,
        valueChild: Directionality(
          textDirection: TextDirection.ltr,
          child: HazeAmountText(amount, style: HazeType.value),
        ),
      ),
    ),
  );
}

class _LinkedValue extends StatelessWidget {
  const _LinkedValue({
    required this.label,
    required this.value,
    this.isAddress = false,
  });
  final String label;
  final String value;
  final bool isAddress;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: HazeSpacing.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: HazeSpacing.xxs),
        Semantics(
          label: '$label, $value',
          excludeSemantics: true,
          textDirection: TextDirection.ltr,
          child: isAddress
              ? HazeChunkedValue(value)
              : Text(
                  value,
                  textDirection: TextDirection.ltr,
                  softWrap: true,
                  style: HazeType.value.copyWith(color: context.secondaryText),
                ),
        ),
      ],
    ),
  );
}
