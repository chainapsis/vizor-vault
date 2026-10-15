import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../data/review.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

/// Presents value, address and memo facts from an immutable native review.
class TransactionValueFlow extends StatelessWidget {
  factory TransactionValueFlow.transaction({
    required TransactionReview review,
    Key? key,
  }) {
    final fields = review.fields;
    final poolLabel = _validatedPoolLabel(fields['pool']);
    final inputs = (fields['inputs'] as List).cast<Map<String, dynamic>>();
    final recipients = review.isMultipleRecipient
        ? review.recipients
        : [review.external];
    return TransactionValueFlow._(
      key: key,
      sourceAmountZat: _inputTotal(inputs),
      recipients: [
        for (var index = 0; index < recipients.length; index++)
          _FlowRecipient(
            address: recipients[index]['address'] as String,
            amountZat: recipients[index]['amount_zat'] as int,
            memoText: review.isMultipleRecipient
                ? review.recipientMemoText(index)
                : review.memoText,
            memoHex: review.isMultipleRecipient
                ? review.recipientMemoHex(index)
                : review.memoHex,
          ),
      ],
      feeZat: review.feeZat,
      changeAddress: review.change['address'] as String,
      changeZat: review.change['amount_zat'] as int,
      poolLabel: poolLabel,
    );
  }

  factory TransactionValueFlow.batchItem({
    required IndependentBatchItemReview item,
    Key? key,
  }) => TransactionValueFlow._(
    key: key,
    sourceAmountZat: _inputTotal(item.inputs),
    recipients: [
      _FlowRecipient(
        address: item.external['address'] as String,
        amountZat: item.recipientZat,
        memoText: item.memoText,
        memoHex: item.memoHex,
      ),
    ],
    feeZat: item.feeZat,
    changeAddress: item.change['address'] as String,
    changeZat: item.change['amount_zat'] as int,
    poolLabel: _validatedPoolLabel(item.fields['pool']),
  );

  const TransactionValueFlow._({
    super.key,
    required this._sourceAmountZat,
    required this._recipients,
    required this._feeZat,
    required this._changeAddress,
    required this._changeZat,
    required this._poolLabel,
  });

  final int _sourceAmountZat;
  final List<_FlowRecipient> _recipients;
  final int _feeZat;
  final String _changeAddress;
  final int _changeZat;
  final String _poolLabel;

  @override
  Widget build(BuildContext context) {
    final branches = <Widget>[
      for (var index = 0; index < _recipients.length; index++)
        _RecipientNode(
          key: ValueKey('value-flow-recipient-$index'),
          index: index,
          count: _recipients.length,
          recipient: _recipients[index],
          poolLabel: _poolLabel,
        ),
      _CompactValueNode(
        key: const ValueKey('value-flow-fee'),
        semanticLabel: 'Network fee, ${formatZat(_feeZat)}',
        semanticOrder: (_recipients.length + 1).toDouble(),
        icon: Icons.toll_outlined,
        label: 'Network fee',
        amountZat: _feeZat,
      ),
      _ChangeNode(
        key: const ValueKey('value-flow-change'),
        address: _changeAddress,
        amountZat: _changeZat,
        poolLabel: _poolLabel,
        semanticOrder: (_recipients.length + 2).toDouble(),
      ),
    ];

    return Semantics(
      key: const ValueKey('transaction-value-flow'),
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SourceNode(amountZat: _sourceAmountZat, poolLabel: _poolLabel),
          const SizedBox(height: HazeSpacing.xs),
          for (var index = 0; index < branches.length; index++)
            _Branch(
              isLast: index == branches.length - 1,
              child: branches[index],
            ),
        ],
      ),
    );
  }
}

int _inputTotal(List<Map<String, dynamic>> inputs) =>
    inputs.fold(0, (total, input) => total + (input['value_zat'] as int));

String _validatedPoolLabel(Object? pool) {
  if (pool != 'ironwood') {
    throw StateError('Unsupported validated pool: $pool');
  }
  return 'Ironwood';
}

class _FlowRecipient {
  const _FlowRecipient({
    required this.address,
    required this.amountZat,
    required this.memoText,
    required this.memoHex,
  });

  final String address;
  final int amountZat;
  final String memoText;
  final String memoHex;
}

class _SourceNode extends StatelessWidget {
  const _SourceNode({required this.amountZat, required this.poolLabel});

  final int amountZat;
  final String poolLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('value-flow-source'),
    container: true,
    sortKey: const OrdinalSortKey(0),
    label:
        'From Account 0, selected input ${formatZat(amountZat)}, input pool $poolLabel',
    excludeSemantics: true,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: context.groupedSurface,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const SizedBox.square(
            dimension: 40,
            child: Icon(Icons.account_balance_wallet_outlined, size: 20),
          ),
        ),
        const SizedBox(width: HazeSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'From Account\u00A00',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: HazeSpacing.xxs),
              Wrap(
                spacing: HazeSpacing.xs,
                runSpacing: HazeSpacing.xxs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Selected input',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  _AmountText(amountZat, emphasized: true),
                ],
              ),
              const SizedBox(height: HazeSpacing.xs),
              _PoolTag(label: 'Input pool', value: poolLabel),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Branch extends StatelessWidget {
  const _Branch({required this.isLast, required this.child});

  final bool isLast;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned(
        left: 0,
        top: 0,
        bottom: 0,
        width: 28,
        child: ExcludeSemantics(
          child: CustomPaint(
            painter: _BranchPainter(
              color: Theme.of(context).dividerColor,
              terminalColor: context.secondaryText,
              isLast: isLast,
            ),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.only(
          left: 28,
          bottom: isLast ? HazeSpacing.xxs : HazeSpacing.sm,
        ),
        child: child,
      ),
    ],
  );
}

class _BranchPainter extends CustomPainter {
  const _BranchPainter({
    required this.color,
    required this.terminalColor,
    required this.isLast,
  });

  final Color color;
  final Color terminalColor;
  final bool isLast;

  @override
  void paint(Canvas canvas, Size size) {
    final branchY = size.height < 32 ? size.height / 2 : 24.0;
    final line = Paint()
      ..color = color
      ..strokeWidth = 1;
    canvas.drawLine(
      const Offset(10, 0),
      Offset(10, isLast ? branchY : size.height),
      line,
    );
    canvas.drawLine(Offset(10, branchY), Offset(size.width, branchY), line);
    canvas.drawCircle(Offset(10, branchY), 2.5, Paint()..color = terminalColor);
  }

  @override
  bool shouldRepaint(covariant _BranchPainter oldDelegate) =>
      color != oldDelegate.color ||
      terminalColor != oldDelegate.terminalColor ||
      isLast != oldDelegate.isLast;
}

class _RecipientNode extends StatefulWidget {
  const _RecipientNode({
    super.key,
    required this.index,
    required this.count,
    required this.recipient,
    required this.poolLabel,
  });

  final int index;
  final int count;
  final _FlowRecipient recipient;
  final String poolLabel;

  @override
  State<_RecipientNode> createState() => _RecipientNodeState();
}

class _RecipientNodeState extends State<_RecipientNode> {
  late bool _expanded = widget.count > 1 && widget.index == 0;

  @override
  Widget build(BuildContext context) {
    final role = widget.count == 1
        ? 'To recipient'
        : 'Recipient ${widget.index + 1}';
    final header = _RecipientHeader(
      index: widget.index,
      role: role,
      amountZat: widget.recipient.amountZat,
      expanded: widget.count == 1 ? null : _expanded,
    );
    final details = _RecipientDetails(
      index: widget.index,
      recipient: widget.recipient,
      poolLabel: widget.poolLabel,
    );
    return Semantics(
      container: true,
      sortKey: OrdinalSortKey(widget.index + 1),
      explicitChildNodes: true,
      child: Material(
        color: context.groupedSurface,
        borderRadius: BorderRadius.circular(HazeRadii.surface),
        clipBehavior: Clip.antiAlias,
        child: widget.count == 1
            ? Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    header,
                    const SizedBox(height: HazeSpacing.sm),
                    details,
                  ],
                ),
              )
            : ExpansionTile(
                key: ValueKey(
                  'value-flow-recipient-disclosure-${widget.index}',
                ),
                initiallyExpanded: _expanded,
                showTrailingIcon: false,
                onExpansionChanged: (expanded) =>
                    setState(() => _expanded = expanded),
                tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                title: header,
                children: [details],
              ),
      ),
    );
  }
}

class _RecipientHeader extends StatelessWidget {
  const _RecipientHeader({
    required this.index,
    required this.role,
    required this.amountZat,
    required this.expanded,
  });

  final int index;
  final String role;
  final int amountZat;
  final bool? expanded;

  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey('value-flow-recipient-summary-$index'),
    label: '$role, ${formatZat(amountZat)}',
    excludeSemantics: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                role,
                key: ValueKey('value-flow-recipient-role-$index'),
                maxLines: 1,
                softWrap: false,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            if (expanded case final expanded?)
              ExcludeSemantics(
                child: Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 24,
                ),
              ),
          ],
        ),
        const SizedBox(height: HazeSpacing.xxs),
        _RecipientAmountText(index: index, amountZat: amountZat),
      ],
    ),
  );
}

class _RecipientAmountText extends StatelessWidget {
  const _RecipientAmountText({required this.index, required this.amountZat});

  final int index;
  final int amountZat;

  @override
  Widget build(BuildContext context) {
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
    final parts = splitZat(amountZat);
    final number = '${parts.significant}${parts.trailing}';
    final amountStyle = TextStyle(
      color: Theme.of(context).colorScheme.onSurface,
      fontFamily: HazeType.uiFamily,
      fontSize: largeText ? 16 : 24,
      fontWeight: FontWeight.w500,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final currencyStyle = amountStyle.copyWith(fontSize: largeText ? 16 : 12);
    final trimmed = context.secondaryText;
    // One exact number: digits Vizor shows inherit the amount colour; the
    // trailing zeros it trims stay visible in the secondary colour.
    TextSpan segment(int start, int end) {
      final cut = parts.significant.length.clamp(start, end);
      return TextSpan(
        style: amountStyle,
        children: [
          if (cut > start) TextSpan(text: number.substring(start, cut)),
          if (end > cut)
            TextSpan(
              text: number.substring(cut, end),
              style: TextStyle(color: trimmed),
            ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final painter = TextPainter(
          text: TextSpan(text: number, style: amountStyle),
          maxLines: 1,
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout();
        final numberFits = painter.width <= constraints.maxWidth;
        painter.dispose();
        final decimal = number.indexOf('.');
        final numberWidget = numberFits || decimal < 0
            ? Text.rich(
                segment(0, number.length),
                key: ValueKey('value-flow-recipient-number-$index'),
                maxLines: 1,
                softWrap: false,
                style: amountStyle,
              )
            : Wrap(
                spacing: 0,
                runSpacing: 0,
                children: [
                  Text.rich(
                    segment(0, decimal + 1),
                    key: ValueKey('value-flow-recipient-integer-$index'),
                    maxLines: 1,
                    softWrap: false,
                    style: amountStyle,
                  ),
                  Text.rich(
                    segment(decimal + 1, number.length),
                    key: ValueKey('value-flow-recipient-fraction-$index'),
                    maxLines: 1,
                    softWrap: false,
                    style: amountStyle,
                  ),
                ],
              );
        return Wrap(
          spacing: 5,
          runSpacing: 0,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            numberWidget,
            Text('ZEC', style: currencyStyle),
          ],
        );
      },
    );
  }
}

class _RecipientDetails extends StatelessWidget {
  const _RecipientDetails({
    required this.index,
    required this.recipient,
    required this.poolLabel,
  });

  final int index;
  final _FlowRecipient recipient;
  final String poolLabel;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _PoolTag(label: 'Recipient output', value: poolLabel),
      const SizedBox(height: HazeSpacing.sm),
      Semantics(
        key: ValueKey('value-flow-recipient-address-$index'),
        label: 'Recipient address, ${recipient.address}',
        textDirection: TextDirection.ltr,
        excludeSemantics: true,
        child: _FullAddress(recipient.address),
      ),
      const SizedBox(height: HazeSpacing.xs),
      ExpansionTile(
        key: ValueKey('value-flow-recipient-memo-$index'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.xs),
        title: const Text('Memo'),
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Memo contents',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: HazeSpacing.xxs),
                Text(recipient.memoText, textDirection: TextDirection.ltr),
                const SizedBox(height: HazeSpacing.xs),
                ExpansionTile(
                  key: ValueKey('value-flow-recipient-memo-bytes-$index'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(
                    bottom: HazeSpacing.xs,
                  ),
                  title: const Text('Inspect memo bytes'),
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'All 512 bytes',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                          const SizedBox(height: HazeSpacing.xxs),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              recipient.memoHex,
                              softWrap: true,
                              overflow: TextOverflow.visible,
                              style: HazeType.value.copyWith(
                                color: context.secondaryText,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ],
  );
}

class _CompactValueNode extends StatelessWidget {
  const _CompactValueNode({
    super.key,
    required this.semanticLabel,
    required this.semanticOrder,
    required this.icon,
    required this.label,
    required this.amountZat,
  });

  final String semanticLabel;
  final double semanticOrder;
  final IconData icon;
  final String label;
  final int amountZat;

  @override
  Widget build(BuildContext context) => _LabelValue(
    semanticLabel: semanticLabel,
    label: label,
    amountZat: amountZat,
    icon: icon,
    semanticOrder: semanticOrder,
  );
}

class _ChangeNode extends StatelessWidget {
  const _ChangeNode({
    super.key,
    required this.address,
    required this.amountZat,
    required this.poolLabel,
    required this.semanticOrder,
  });

  final String address;
  final int amountZat;
  final String poolLabel;
  final double semanticOrder;

  @override
  Widget build(BuildContext context) {
    final zero = amountZat == 0;
    final returnCopy = zero ? 'No value returned' : 'Returns to Account\u00A00';
    final semanticReturnCopy = zero
        ? 'No value returned to Account 0'
        : 'Returns to Account 0';
    return Semantics(
      container: true,
      sortKey: OrdinalSortKey(semanticOrder),
      label:
          'Change retained, ${formatZat(amountZat)}, $semanticReturnCopy, change pool $poolLabel, address $address',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _LabelValue(
            label: 'Change retained',
            amountZat: amountZat,
            icon: Icons.keyboard_return,
            valueColor: Theme.of(context).colorScheme.onSurface,
          ),
          const SizedBox(height: HazeSpacing.xxs),
          Text(returnCopy, style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: HazeSpacing.xs),
          _PoolTag(label: 'Change output', value: poolLabel),
          const SizedBox(height: HazeSpacing.sm),
          _FullAddress(address),
        ],
      ),
    );
  }
}

class _LabelValue extends StatelessWidget {
  const _LabelValue({
    this.semanticLabel,
    required this.label,
    required this.amountZat,
    this.icon,
    this.valueColor,
    this.semanticOrder,
  });

  final String? semanticLabel;
  final String label;
  final int amountZat;
  final IconData? icon;
  final Color? valueColor;
  final double? semanticOrder;

  @override
  Widget build(BuildContext context) {
    final labelWidget = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icon case final icon?) ...[
          Icon(icon, size: 16, color: context.secondaryText),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    );
    final valueWidget = _AmountText(amountZat, color: valueColor);
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
        if (largeText || constraints.maxWidth < 280) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              labelWidget,
              const SizedBox(height: HazeSpacing.xxs),
              valueWidget,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: labelWidget),
            const SizedBox(width: HazeSpacing.sm),
            Flexible(child: valueWidget),
          ],
        );
      },
    );
    if (semanticLabel == null) return content;
    return Semantics(
      container: true,
      sortKey: semanticOrder == null ? null : OrdinalSortKey(semanticOrder!),
      label: semanticLabel,
      excludeSemantics: true,
      child: content,
    );
  }
}

class _AmountText extends StatelessWidget {
  const _AmountText(this.amountZat, {this.emphasized = false, this.color});

  final int amountZat;
  final bool emphasized;
  final Color? color;

  @override
  Widget build(BuildContext context) => HazeAmountText(
    amountZat,
    style:
        (emphasized
                ? Theme.of(context).textTheme.titleMedium
                : Theme.of(context).textTheme.bodyMedium)
            ?.copyWith(
              color: color,
              fontFamily: HazeType.uiFamily,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
  );
}

class _PoolTag extends StatelessWidget {
  const _PoolTag({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.raisedSurface,
      borderRadius: BorderRadius.circular(HazeRadii.pill),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Text(
        '$label · $value',
        style: Theme.of(context).textTheme.labelMedium,
      ),
    ),
  );
}

class _FullAddress extends StatelessWidget {
  const _FullAddress(this.address);

  final String address;

  @override
  Widget build(BuildContext context) =>
      HazeChunkedValue(address, style: HazeType.value);
}
