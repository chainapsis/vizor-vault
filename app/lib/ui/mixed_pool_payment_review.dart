import 'package:flutter/material.dart';

import '../data/review.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

/// Review content only; the request route owns scrolling and approval.
class MixedPoolPaymentReview extends StatelessWidget {
  const MixedPoolPaymentReview({super.key, required this.review});

  final MixedPoolReview review;

  @override
  Widget build(BuildContext context) => Column(
    key: ValueKey('mixed-pool-payment-${review.reviewHash}'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Zcash testnet', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: HazeSpacing.xs),
      Wrap(
        spacing: HazeSpacing.sm,
        runSpacing: HazeSpacing.xs,
        children: [
          Text('1 transaction', style: Theme.of(context).textTheme.labelMedium),
          Text('2 input pools', style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
      const SizedBox(height: HazeSpacing.lg),
      _PublicPoolNotice(review: review),
      const SizedBox(height: HazeSpacing.lg),
      HazeSurface(
        padding: const EdgeInsets.all(HazeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'From Account 0',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: HazeSpacing.md),
            _AmountRow(
              label: 'Orchard input',
              amountZat: review.orchardInputZat,
            ),
            const SizedBox(height: HazeSpacing.sm),
            _AmountRow(
              label: 'Ironwood input',
              amountZat: review.ironwoodInputZat,
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: HazeSpacing.sm),
              child: Divider(height: 1),
            ),
            _AmountRow(
              label: 'Selected input',
              amountZat: review.selectedInputTotalZat,
            ),
          ],
        ),
      ),
      const SizedBox(height: HazeSpacing.xs),
      _FlowStep(
        child: HazeSurface(
          padding: const EdgeInsets.all(HazeSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Recipient receives',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: HazeSpacing.xxs),
              _ExactAmount(amountZat: review.recipientZat, emphasized: true),
              const SizedBox(height: HazeSpacing.sm),
              // This closed profile verifies both outputs in Ironwood.
              // Address prefixes do not choose the output pool.
              Text(
                'Recipient output · Ironwood',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: HazeSpacing.sm),
              _FullValue(
                key: const ValueKey('mixed-pool-recipient-address'),
                label: 'Recipient address',
                value: review.external['address'] as String,
              ),
              const SizedBox(height: HazeSpacing.xs),
              ExpansionTile(
                key: const ValueKey('mixed-pool-recipient-memo'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.xs),
                title: const Text('Memo'),
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      review.memoText,
                      textDirection: TextDirection.ltr,
                    ),
                  ),
                  ExpansionTile(
                    key: const ValueKey('mixed-pool-recipient-memo-bytes'),
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Inspect memo bytes'),
                    children: [
                      _FullValue(label: 'All 512 bytes', value: review.memoHex),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      _FlowStep(
        child: _AmountRow(label: 'Network fee', amountZat: review.feeZat),
      ),
      _FlowStep(
        isLast: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _AmountRow(
              label: 'Change retained',
              amountZat: review.change['amount_zat'] as int,
            ),
            const SizedBox(height: HazeSpacing.xs),
            Text(
              'Change output · Ironwood · Account 0',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: HazeSpacing.sm),
            _FullValue(
              key: const ValueKey('mixed-pool-change-address'),
              label: 'Change address',
              value: review.change['address'] as String,
            ),
          ],
        ),
      ),
      const SizedBox(height: HazeSpacing.lg),
      _AmountRow(
        label: 'Total leaving Account 0',
        amountZat: review.totalDebitZat,
      ),
      const SizedBox(height: HazeSpacing.xxs),
      Text(
        'Includes the network fee.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: HazeSpacing.lg),
      ExpansionTile(
        key: const ValueKey('mixed-pool-balance-details'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.sm),
        title: const Text('Pool balance details'),
        children: [
          Text(
            'Each signed balance is inputs minus outputs for that pool. '
            'Positive is net out; negative is net in. These net amounts are public.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: HazeSpacing.md),
          _SignedPoolBalance(
            label: 'Orchard',
            valueZat: review.orchardValueBalanceZat,
          ),
          const SizedBox(height: HazeSpacing.sm),
          _SignedPoolBalance(
            label: 'Ironwood',
            valueZat: review.ironwoodValueBalanceZat,
          ),
          const SizedBox(height: HazeSpacing.md),
          _AmountRow(
            label: 'Combined balance · network fee',
            amountZat: review.feeZat,
          ),
        ],
      ),
      ExpansionTile(
        key: const ValueKey('mixed-pool-request-details'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.sm),
        title: const Text('Request details'),
        children: [
          _FullValue(label: 'Expiry height', value: '${review.expiryHeight}'),
          const SizedBox(height: HazeSpacing.md),
          _FullValue(label: 'Request digest', value: review.requestDigest),
          const SizedBox(height: HazeSpacing.md),
          _FullValue(label: 'Review hash', value: review.reviewHash),
          const SizedBox(height: HazeSpacing.md),
          _FullValue(label: 'Effect hash', value: review.effectHash),
          const SizedBox(height: HazeSpacing.md),
          _FullValue(
            label: 'Account commitment',
            value: review.accountCommitmentHex,
          ),
          const SizedBox(height: HazeSpacing.md),
          Text(
            'Haze cannot check the latest chain height or whether these inputs '
            'are still unspent while offline.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ],
  );
}

class _PublicPoolNotice extends StatelessWidget {
  const _PublicPoolNotice({required this.review});
  final MixedPoolReview review;

  @override
  Widget build(BuildContext context) => HazeSurface(
    padding: const EdgeInsets.all(HazeSpacing.md),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 20, color: context.warningMark),
        const SizedBox(width: HazeSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Cross-pool amounts are public',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: HazeSpacing.xxs),
              Text(
                '${formatZat(review.orchardValueBalanceZat)} leaves Orchard '
                'in this transaction. This net amount is not the recipient payment.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _FlowStep extends StatelessWidget {
  const _FlowStep({required this.child, this.isLast = false});
  final Widget child;
  final bool isLast;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      PositionedDirectional(
        start: 8,
        top: 0,
        bottom: isLast ? null : 0,
        height: isLast ? 24 : null,
        width: 1,
        child: ColoredBox(color: Theme.of(context).dividerColor),
      ),
      PositionedDirectional(
        start: 8,
        top: 24,
        width: 16,
        height: 1,
        child: ColoredBox(color: Theme.of(context).dividerColor),
      ),
      PositionedDirectional(
        start: 5,
        top: 21,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.secondaryText,
            shape: BoxShape.circle,
          ),
          child: const SizedBox.square(dimension: 7),
        ),
      ),
      Padding(
        padding: const EdgeInsetsDirectional.only(
          start: 28,
          bottom: HazeSpacing.lg,
        ),
        child: child,
      ),
    ],
  );
}

class _AmountRow extends StatelessWidget {
  const _AmountRow({required this.label, required this.amountZat});
  final String label;
  final int amountZat;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label, ${formatZat(amountZat)}',
    excludeSemantics: true,
    child: LayoutBuilder(
      builder: (context, bounds) {
        final labelWidget = Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium,
        );
        final amountWidget = _ExactAmount(amountZat: amountZat);
        if (bounds.maxWidth < 280 ||
            MediaQuery.textScalerOf(context).scale(14) >= 21) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              labelWidget,
              const SizedBox(height: HazeSpacing.xxs),
              amountWidget,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: labelWidget),
            const SizedBox(width: HazeSpacing.sm),
            Flexible(child: amountWidget),
          ],
        );
      },
    ),
  );
}

class _SignedPoolBalance extends StatelessWidget {
  const _SignedPoolBalance({required this.label, required this.valueZat});
  final String label;
  final int valueZat;

  @override
  Widget build(BuildContext context) {
    final direction = valueZat > 0
        ? 'Net out'
        : valueZat < 0
        ? 'Net in'
        : 'No net movement';
    final sign = valueZat > 0
        ? '+'
        : valueZat < 0
        ? '−'
        : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$label · $direction',
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: HazeSpacing.xxs),
        _ExactAmount(amountZat: valueZat.abs(), sign: sign),
      ],
    );
  }
}

class _ExactAmount extends StatelessWidget {
  const _ExactAmount({
    required this.amountZat,
    this.emphasized = false,
    this.sign = '',
  });
  final int amountZat;
  final bool emphasized;
  final String sign;

  @override
  Widget build(BuildContext context) {
    final number = '$sign${formatZat(amountZat).replaceFirst(' ZEC', '')}';
    final large = MediaQuery.textScalerOf(context).scale(14) >= 21;
    final style = TextStyle(
      fontFamily: HazeType.uiFamily,
      fontSize: emphasized && !large ? 24 : 16,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
      height: 1.4,
      color: Theme.of(context).colorScheme.onSurface,
    );
    return Semantics(
      label: '$number ZEC',
      excludeSemantics: true,
      textDirection: TextDirection.ltr,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final painter = TextPainter(
              text: TextSpan(text: number, style: style),
              textDirection: TextDirection.ltr,
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            )..layout();
            final fits = painter.width <= bounds.maxWidth;
            painter.dispose();
            final point = number.indexOf('.');
            return Wrap(
              spacing: 5,
              runSpacing: 0,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                if (fits)
                  Text(number, style: style, softWrap: false)
                else
                  Wrap(
                    children: [
                      Text(
                        number.substring(0, point + 1),
                        style: style,
                        softWrap: false,
                      ),
                      Text(
                        number.substring(point + 1),
                        style: style,
                        softWrap: false,
                      ),
                    ],
                  ),
                Text(
                  'ZEC',
                  style: style.copyWith(
                    fontSize: emphasized && !large ? 13 : 16,
                    color: context.secondaryText,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _FullValue extends StatelessWidget {
  const _FullValue({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: HazeSpacing.xxs),
      Semantics(
        label: '$label, $value',
        excludeSemantics: true,
        textDirection: TextDirection.ltr,
        child: Text(
          value,
          textDirection: TextDirection.ltr,
          softWrap: true,
          overflow: TextOverflow.visible,
          style: HazeType.value.copyWith(color: context.secondaryText),
        ),
      ),
    ],
  );
}
