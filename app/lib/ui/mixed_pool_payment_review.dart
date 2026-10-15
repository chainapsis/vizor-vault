import 'package:flutter/material.dart';

import '../data/review.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

typedef _Pool = ({String name, int inputZat, int balanceZat});

/// Review content only; the request route owns scrolling, approval and the
/// total leaving Account 0 (compact dock at ordinary text, scrollable body at
/// large text).
class MixedPoolPaymentReview extends StatelessWidget {
  const MixedPoolPaymentReview({super.key, required this.review});

  final MixedPoolReview review;

  /// The same scope the decision dock shows for this profile.
  static const scopeLabels = ['One transaction', 'Orchard + Ironwood inputs'];

  List<_Pool> get _pools => [
    (
      name: 'Orchard',
      inputZat: review.orchardInputZat,
      balanceZat: review.orchardValueBalanceZat,
    ),
    (
      name: 'Ironwood',
      inputZat: review.ironwoodInputZat,
      balanceZat: review.ironwoodValueBalanceZat,
    ),
  ];

  int get _changeZat => review.change['amount_zat'] as int;

  /// The validated value balances place both outputs in one pool: the pool
  /// whose inputs minus its balance equal recipient plus change. Address
  /// prefixes never choose the output pool.
  String get _outputPool => _pools
      .singleWhere(
        (pool) =>
            pool.inputZat - pool.balanceZat == review.recipientZat + _changeZat,
      )
      .name;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final pools = _pools;
    final outputPool = _outputPool;
    return Column(
      key: ValueKey('mixed-pool-payment-${review.reviewHash}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Zcash testnet', style: text.bodySmall),
        const SizedBox(height: HazeSpacing.xs),
        const HazeScopeLine(labels: scopeLabels),
        const SizedBox(height: HazeSpacing.lg),
        _PublicPoolNotice(pools: pools),
        const SizedBox(height: HazeSpacing.lg),
        HazeSurface(
          padding: const EdgeInsets.all(HazeSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('From Account 0', style: text.titleMedium),
              const SizedBox(height: HazeSpacing.md),
              for (final (index, pool) in pools.indexed) ...[
                if (index > 0) const SizedBox(height: HazeSpacing.sm),
                _PoolInputRow(
                  key: ValueKey('mixed-pool-input-${pool.name.toLowerCase()}'),
                  pool: pool.name,
                  amountZat: pool.inputZat,
                  public: pool.balanceZat > 0,
                ),
              ],
              const Padding(
                padding: EdgeInsets.symmetric(vertical: HazeSpacing.sm),
                child: Divider(height: 1),
              ),
              _FactAmountRow(
                key: const ValueKey('mixed-pool-selected-input'),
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
                Text('To recipient', style: text.labelLarge),
                const SizedBox(height: HazeSpacing.xxs),
                _RecipientAmount(amountZat: review.recipientZat),
                const SizedBox(height: HazeSpacing.sm),
                Text('Recipient output · $outputPool', style: text.labelMedium),
                const SizedBox(height: HazeSpacing.sm),
                HazeChunkedValue(
                  review.external['address'] as String,
                  key: const ValueKey('mixed-pool-recipient-address'),
                  semanticsLabel:
                      'Recipient address, ${review.external['address']}',
                ),
                const SizedBox(height: HazeSpacing.xs),
                ExpansionTile(
                  key: const ValueKey('mixed-pool-recipient-memo'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(
                    bottom: HazeSpacing.xs,
                  ),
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
                        _FullValue(
                          label: 'All 512 bytes',
                          value: review.memoHex,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        _FlowStep(
          child: _FactAmountRow(
            key: const ValueKey('mixed-pool-network-fee'),
            label: 'Network fee',
            amountZat: review.feeZat,
          ),
        ),
        _FlowStep(
          isLast: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _FactAmountRow(
                key: const ValueKey('mixed-pool-change-retained'),
                label: 'Change retained',
                amountZat: _changeZat,
              ),
              const SizedBox(height: HazeSpacing.xxs),
              Text('Returns to Account 0', style: text.labelMedium),
              const SizedBox(height: HazeSpacing.xs),
              Text('Change output · $outputPool', style: text.labelMedium),
              const SizedBox(height: HazeSpacing.sm),
              HazeChunkedValue(
                review.change['address'] as String,
                key: const ValueKey('mixed-pool-change-address'),
                semanticsLabel: 'Change address, ${review.change['address']}',
              ),
            ],
          ),
        ),
        ExpansionTile(
          key: const ValueKey('mixed-pool-movement'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.sm),
          expandedAlignment: AlignmentDirectional.centerStart,
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: const Text('Pool movement'),
          children: [
            Text(
              'Net amounts that move between pools are public.',
              style: text.bodyMedium,
            ),
            const SizedBox(height: HazeSpacing.md),
            for (final pool in pools) ...[
              _FactAmountRow(
                key: ValueKey('mixed-pool-movement-${pool.name.toLowerCase()}'),
                label: pool.balanceZat > 0
                    ? 'Leaves ${pool.name}'
                    : pool.balanceZat < 0
                    ? 'Enters ${pool.name}'
                    : 'No net movement · ${pool.name}',
                amountZat: pool.balanceZat.abs(),
              ),
              const SizedBox(height: HazeSpacing.sm),
            ],
            _FactAmountRow(
              key: const ValueKey('mixed-pool-movement-fee'),
              label: 'Difference, paid as fee',
              amountZat: pools.fold(0, (sum, pool) => sum + pool.balanceZat),
            ),
          ],
        ),
        ExpansionTile(
          key: const ValueKey('mixed-pool-request-details'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.sm),
          expandedAlignment: AlignmentDirectional.centerStart,
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: const Text('Request details'),
          children: [
            _FullValue(label: 'Expiry height', value: '${review.expiryHeight}'),
            for (final pool in pools) ...[
              const SizedBox(height: HazeSpacing.md),
              _FullValue(
                label: '${pool.name} value balance',
                value: _signedZat(pool.balanceZat),
              ),
            ],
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
              style: text.bodySmall,
            ),
          ],
        ),
      ],
    );
  }
}

/// A signed native value balance: positive is net out of the pool.
String _signedZat(int value) => value > 0
    ? '+${formatZat(value)}'
    : value < 0
    ? '−${formatZat(-value)}'
    : formatZat(0);

TextStyle? _valueStyle(BuildContext context) =>
    Theme.of(context).textTheme.labelLarge?.copyWith(
      color: Theme.of(context).colorScheme.onSurface,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

class _PublicPoolNotice extends StatelessWidget {
  const _PublicPoolNotice({required this.pools});
  final List<_Pool> pools;

  @override
  Widget build(BuildContext context) {
    // Validated balances sum to the fee, so at least one pool is net out.
    final leaving = [
      for (final pool in pools)
        if (pool.balanceZat > 0) pool,
    ];
    final single = leaving.length == 1;
    final movement = leaving
        .map((pool) => '${formatZat(pool.balanceZat)} leaves ${pool.name}')
        .join(' and ');
    return HazeNotice(
      key: const ValueKey('mixed-pool-public-notice'),
      tone: HazeNoticeTone.caution,
      title: single
          ? 'Cross-pool amount is public'
          : 'Cross-pool amounts are public',
      body:
          '$movement in this transaction. '
          '${single ? 'It is' : 'These amounts are'} not the recipient payment.',
    );
  }
}

class _FactAmountRow extends StatelessWidget {
  const _FactAmountRow({
    super.key,
    required this.label,
    required this.amountZat,
  });
  final String label;
  final int amountZat;

  @override
  Widget build(BuildContext context) => HazeFactRow(
    label: label,
    labelStyle: Theme.of(context).textTheme.bodyMedium,
    valueChild: HazeAmountText(amountZat, style: _valueStyle(context)),
  );
}

/// A pool input row; the net-out pool carries an outlined Public tag after
/// its label. Geometry follows [HazeFactRow].
class _PoolInputRow extends StatelessWidget {
  const _PoolInputRow({
    super.key,
    required this.pool,
    required this.amountZat,
    required this.public,
  });
  final String pool;
  final int amountZat;
  final bool public;

  @override
  Widget build(BuildContext context) {
    final label = '$pool input';
    if (!public) return _FactAmountRow(label: label, amountZat: amountZat);
    final labelStyle = Theme.of(context).textTheme.bodyMedium;
    final labelWidget = Semantics(
      label: '$label, net amount public',
      excludeSemantics: true,
      child: Wrap(
        spacing: HazeSpacing.xs,
        runSpacing: HazeSpacing.xxs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(label, style: labelStyle),
          const _PublicTag(),
        ],
      ),
    );
    final value = HazeAmountText(amountZat, style: _valueStyle(context));
    return LayoutBuilder(
      builder: (context, bounds) => MergeSemantics(
        child: HazeFactRow.stacks(context, bounds.maxWidth)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  labelWidget,
                  const SizedBox(height: HazeSpacing.xxs),
                  value,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: labelWidget),
                  const SizedBox(width: HazeSpacing.md),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: bounds.maxWidth * 0.6,
                    ),
                    child: value,
                  ),
                ],
              ),
      ),
    );
  }
}

class _PublicTag extends StatelessWidget {
  const _PublicTag();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border.all(color: context.warningMark),
      borderRadius: BorderRadius.circular(HazeRadii.pill),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Text(
        'Public',
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: context.warningMark),
      ),
    ),
  );
}

/// The recipient hero amount: complete value, trailing zeros in the secondary
/// colour, smaller unit; reflows only after the decimal point or before ZEC.
class _RecipientAmount extends StatelessWidget {
  const _RecipientAmount({required this.amountZat});
  final int amountZat;

  @override
  Widget build(BuildContext context) {
    final large = MediaQuery.textScalerOf(context).scale(14) >= 21;
    final spans = [
      for (final span in hazeAmountSpans(
        context,
        amountZat,
        unitStyle: TextStyle(
          fontSize: large ? 16 : 13,
          color: context.secondaryText,
        ),
      ))
        if (span case TextSpan(:final text?, :final style)
            when text.contains('.'))
          TextSpan(text: text.replaceFirst('.', '.​'), style: style)
        else
          span,
    ];
    return Text.rich(
      key: const ValueKey('mixed-pool-recipient-amount'),
      TextSpan(
        style: TextStyle(
          fontFamily: HazeType.uiFamily,
          fontSize: large ? 16 : 24,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
          height: 1.4,
          color: Theme.of(context).colorScheme.onSurface,
        ),
        children: spans,
      ),
      textDirection: TextDirection.ltr,
      semanticsLabel: formatZat(amountZat),
    );
  }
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

class _FullValue extends StatelessWidget {
  const _FullValue({required this.label, required this.value});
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
