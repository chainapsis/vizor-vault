import 'package:flutter/material.dart';

import '../data/review.dart' show formatZat;
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

/// Ownership established by the native review adapter.
///
/// Presentation code must not infer ownership from an address or pool.
enum VerifiedOutputOwnership { recipient, retained }

@immutable
class VerifiedValueSource {
  const VerifiedValueSource({
    required this.accountLabel,
    required this.selectedInputZat,
    this.amountLabel = 'Selected input',
    this.poolLabel,
  });

  final String accountLabel;
  final int selectedInputZat;
  final String amountLabel;
  final String? poolLabel;
}

@immutable
class VerifiedMemoFacts {
  const VerifiedMemoFacts({required this.displayText, required this.rawHex});

  final String displayText;
  final String rawHex;
}

@immutable
class VerifiedValueOutput {
  const VerifiedValueOutput({
    required this.ownership,
    required this.amountZat,
    required this.poolLabel,
    this.address,
    this.memo,
    this.label,
    this.ownershipNote,
    this.visibilityNote,
  });

  final VerifiedOutputOwnership ownership;
  final int amountZat;
  final String poolLabel;

  /// Null when the verified projection does not include an output address.
  final String? address;
  final VerifiedMemoFacts? memo;
  final String? label;
  final String? ownershipNote;
  final String? visibilityNote;
}

@immutable
class VerifiedValueFlowFacts {
  VerifiedValueFlowFacts({
    required this.source,
    required List<VerifiedValueOutput> outputs,
    required this.networkFeeZat,
  }) : outputs = List.unmodifiable(outputs);

  final VerifiedValueSource source;
  final List<VerifiedValueOutput> outputs;
  final int networkFeeZat;
}

/// Displays only value-flow facts supplied by a verified native adapter.
///
/// This widget does not calculate ownership, change, pools, fees or totals.
/// The decision dock owns the single total-debit presentation.
class VerifiedValueFlow extends StatelessWidget {
  const VerifiedValueFlow({super.key, required this.facts});

  final VerifiedValueFlowFacts facts;

  @override
  Widget build(BuildContext context) {
    final recipients = facts.outputs
        .where(
          (output) => output.ownership == VerifiedOutputOwnership.recipient,
        )
        .toList(growable: false);
    final retained = facts.outputs
        .where((output) => output.ownership == VerifiedOutputOwnership.retained)
        .toList(growable: false);
    final branches = <Widget>[];

    for (var index = 0; index < recipients.length; index++) {
      branches.add(
        _VerifiedOutputCard(
          key: ValueKey('verified-value-output-$index'),
          outputIndex: index,
          ownershipIndex: index,
          ownershipCount: recipients.length,
          output: recipients[index],
        ),
      );
    }
    branches.add(_NetworkFee(amountZat: facts.networkFeeZat));
    if (retained.isEmpty) {
      branches.add(const _NoChange());
    } else {
      for (var index = 0; index < retained.length; index++) {
        final outputIndex = recipients.length + index;
        branches.add(
          _VerifiedOutputCard(
            key: ValueKey('verified-value-output-$outputIndex'),
            outputIndex: outputIndex,
            ownershipIndex: index,
            ownershipCount: retained.length,
            output: retained[index],
          ),
        );
      }
    }

    return Semantics(
      key: const ValueKey('verified-value-flow'),
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _VerifiedSource(source: facts.source),
          const SizedBox(height: HazeSpacing.xs),
          for (var index = 0; index < branches.length; index++)
            _FlowBranch(
              isLast: index == branches.length - 1,
              child: branches[index],
            ),
        ],
      ),
    );
  }
}

class _VerifiedSource extends StatelessWidget {
  const _VerifiedSource({required this.source});

  final VerifiedValueSource source;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('verified-value-source'),
    container: true,
    label: [
      'From ${source.accountLabel}',
      '${source.amountLabel.toLowerCase()} ${formatZat(source.selectedInputZat)}',
      if (source.poolLabel case final pool?) 'input pool $pool',
    ].join(', '),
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
                'From ${source.accountLabel}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: HazeSpacing.xxs),
              _AmountFact(
                label: source.amountLabel,
                amountZat: source.selectedInputZat,
                emphasized: true,
              ),
              if (source.poolLabel case final pool?) ...[
                const SizedBox(height: HazeSpacing.xs),
                _PoolFact(label: 'Input pool', value: pool),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class _VerifiedOutputCard extends StatelessWidget {
  const _VerifiedOutputCard({
    super.key,
    required this.outputIndex,
    required this.ownershipIndex,
    required this.ownershipCount,
    required this.output,
  });

  final int outputIndex;
  final int ownershipIndex;
  final int ownershipCount;
  final VerifiedValueOutput output;

  String get _title =>
      output.label ??
      switch (output.ownership) {
        VerifiedOutputOwnership.recipient =>
          ownershipCount == 1
              ? 'To recipient'
              : 'Recipient ${ownershipIndex + 1} of $ownershipCount',
        VerifiedOutputOwnership.retained =>
          ownershipCount == 1
              ? 'Change retained'
              : 'Change retained ${ownershipIndex + 1} of $ownershipCount',
      };

  String get _poolLabel => switch (output.ownership) {
    VerifiedOutputOwnership.recipient => 'Recipient output',
    VerifiedOutputOwnership.retained => 'Change output',
  };

  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey('verified-value-output-semantics-$outputIndex'),
    container: true,
    explicitChildNodes: true,
    child: Material(
      color: context.groupedSurface,
      borderRadius: BorderRadius.circular(HazeRadii.surface),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              key: ValueKey('verified-value-output-summary-$outputIndex'),
              label: '$_title, ${formatZat(output.amountZat)}',
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_title, style: Theme.of(context).textTheme.labelLarge),
                  const SizedBox(height: HazeSpacing.xxs),
                  _AmountFact(label: 'Amount', amountZat: output.amountZat),
                ],
              ),
            ),
            if (output.ownershipNote case final note?) ...[
              const SizedBox(height: HazeSpacing.xs),
              Text(note),
            ],
            const SizedBox(height: HazeSpacing.sm),
            Semantics(
              key: ValueKey('verified-value-output-pool-$outputIndex'),
              label: '$_poolLabel, ${output.poolLabel}',
              excludeSemantics: true,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _PoolFact(label: _poolLabel, value: output.poolLabel),
              ),
            ),
            if (output.address case final address?) ...[
              const SizedBox(height: HazeSpacing.sm),
              Semantics(
                key: ValueKey('verified-value-output-address-$outputIndex'),
                label: 'Full address, $address',
                textDirection: TextDirection.ltr,
                excludeSemantics: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Full address',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(height: HazeSpacing.xxs),
                    HazeChunkedValue(address),
                  ],
                ),
              ),
            ],
            if (output.visibilityNote case final note?) ...[
              const SizedBox(height: HazeSpacing.xs),
              Text(note),
            ],
            if (output.memo case final memo?) ...[
              const SizedBox(height: HazeSpacing.sm),
              _MemoFacts(outputIndex: outputIndex, memo: memo),
            ],
          ],
        ),
      ),
    ),
  );
}

class _MemoFacts extends StatelessWidget {
  const _MemoFacts({required this.outputIndex, required this.memo});

  final int outputIndex;
  final VerifiedMemoFacts memo;

  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey('verified-value-output-memo-$outputIndex'),
    container: true,
    explicitChildNodes: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Message', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: HazeSpacing.xxs),
        Text(memo.displayText, textDirection: TextDirection.ltr),
        ExpansionTile(
          key: ValueKey('verified-value-output-memo-bytes-$outputIndex'),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: HazeSpacing.xs),
          title: const Text('Inspect memo bytes'),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: HazeChunkedValue(
                memo.rawHex,
                style: HazeType.value,
                semanticsLabel: 'Raw memo bytes, ${memo.rawHex}',
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _NetworkFee extends StatelessWidget {
  const _NetworkFee({required this.amountZat});

  final int amountZat;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('verified-value-network-fee'),
    container: true,
    label: 'Network fee, ${formatZat(amountZat)}',
    excludeSemantics: true,
    child: _AmountFact(
      label: 'Network fee',
      amountZat: amountZat,
      icon: Icons.toll_outlined,
    ),
  );
}

class _NoChange extends StatelessWidget {
  const _NoChange();

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('verified-value-no-change'),
    container: true,
    label: 'No change returned',
    excludeSemantics: true,
    child: const Text('No change returned'),
  );
}

class _AmountFact extends StatelessWidget {
  const _AmountFact({
    required this.label,
    required this.amountZat,
    this.icon,
    this.emphasized = false,
  });

  final String label;
  final int amountZat;
  final IconData? icon;
  final bool emphasized;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final stacked = HazeFactRow.stacks(context, bounds.maxWidth);
      return HazeFactRow(
        label: label,
        labelChild: icon == null
            ? Text(label)
            : Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 16, color: context.secondaryText),
                  const SizedBox(width: 6),
                  Flexible(child: Text(label)),
                ],
              ),
        valueChild: HazeAmountText(
          amountZat,
          key: ValueKey('verified-value-amount-$label-$amountZat'),
          textAlign: stacked ? TextAlign.start : TextAlign.end,
          style:
              (emphasized
                      ? Theme.of(context).textTheme.titleMedium
                      : Theme.of(context).textTheme.bodyMedium)
                  ?.copyWith(
                    fontFamily: HazeType.uiFamily,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
        ),
      );
    },
  );
}

class _PoolFact extends StatelessWidget {
  const _PoolFact({required this.label, required this.value});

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

class _FlowBranch extends StatelessWidget {
  const _FlowBranch({required this.isLast, required this.child});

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
