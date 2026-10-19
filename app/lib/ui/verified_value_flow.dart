import 'package:flutter/material.dart';

import '../data/review.dart' show formatZat;
import 'app_theme.dart';
import 'task_components.dart';
import 'review_route.dart';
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
    this.amountLabel = 'Spending from',
    this.poolLabel,
    this.hasPublicInputs = false,
  });

  final String accountLabel;
  final int selectedInputZat;
  final String amountLabel;
  final String? poolLabel;
  final bool hasPublicInputs;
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
    this.ownershipNote,
  });

  final VerifiedOutputOwnership ownership;
  final int amountZat;
  final String? poolLabel;

  /// Null when the verified projection does not include an output address.
  final String? address;
  final VerifiedMemoFacts? memo;
  final String? ownershipNote;
}

@immutable
class VerifiedValueFlowFacts {
  VerifiedValueFlowFacts({
    required this.source,
    required List<VerifiedValueOutput> outputs,
    required this.networkFeeZat,
    this.action = 'Send',
    this.headlineAmountZat,
    this.externalDebitZat,
    this.crossPoolAmountsPublic = false,
    this.showResult = true,
    this.showFee = true,
  }) : outputs = List.unmodifiable(outputs);

  final VerifiedValueSource source;
  final List<VerifiedValueOutput> outputs;
  final int networkFeeZat;
  final String action;
  final int? headlineAmountZat;
  final int? externalDebitZat;
  final bool crossPoolAmountsPublic;
  final bool showResult;
  final bool showFee;
}

/// Presents a native-verified transaction, without granting signing authority.
/// Pool/ownership facts are supplied by adapters; address prefixes prove neither.
class VerifiedValueFlow extends StatelessWidget {
  const VerifiedValueFlow({
    super.key,
    required this.facts,
    this.supportDetails,
    this.compact = false,
  });
  final VerifiedValueFlowFacts facts;
  final Widget? supportDetails;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final recipients = facts.outputs
        .where((o) => o.ownership == VerifiedOutputOwnership.recipient)
        .toList();
    final retained = facts.outputs
        .where((o) => o.ownership == VerifiedOutputOwnership.retained)
        .toList();
    final destinations = recipients.isNotEmpty ? recipients : retained;
    final amount =
        facts.headlineAmountZat ??
        destinations.fold<int>(0, (sum, o) => sum + o.amountZat);
    final publicRecipient = recipients.any((o) => o.poolLabel == 'Transparent');
    final publicRetained = retained.any((o) => o.poolLabel == 'Transparent');
    final knownRecipientPools = recipients.every((o) => o.poolLabel != null);
    final publicSource =
        facts.source.hasPublicInputs ||
        facts.source.poolLabel?.contains('Transparent') == true;
    final privatePayment =
        recipients.isNotEmpty &&
        !publicRecipient &&
        knownRecipientPools &&
        !publicSource &&
        !publicRetained &&
        !facts.crossPoolAmountsPublic &&
        facts.source.poolLabel != null;
    final resultTitle = facts.action == 'Shield'
        ? 'Becomes private'
        : facts.action == 'Move'
        ? 'Stays in your wallet'
        : recipients.isEmpty
        ? 'Stays in your wallet'
        : publicRecipient
        ? recipients.length == 1
              ? 'Public recipient'
              : 'Includes a public recipient'
        : publicSource || publicRetained
        ? 'Includes public funds'
        : !knownRecipientPools
        ? 'Checked payment'
        : privatePayment
        ? 'Private payment'
        : recipients.length == 1
        ? 'Shielded recipient'
        : 'Shielded recipients';
    final resultBody = facts.action == 'Shield'
        ? publicSource
              ? 'These funds become shielded in your wallet. Their public source addresses and amounts remain on the blockchain.'
              : 'These funds move into the shielded pool and stay in your wallet.'
        : facts.action == 'Move'
        ? 'Only the pool changes. Nothing is sent to anyone else.'
        : recipients.isEmpty
        ? 'These funds remain in this account.'
        : publicRecipient
        ? recipients.length == 1
              ? 'This amount and address will be visible on the blockchain.'
              : 'Public recipient amounts and addresses will be visible on the blockchain.'
        : publicSource || publicRetained
        ? 'Transparent addresses and their amounts are public on the blockchain.'
        : !knownRecipientPools
        ? 'The complete destination and checked amounts are shown below.'
        : privatePayment
        ? 'Amount, sender and recipient stay shielded.'
        : publicSource
        ? recipients.length == 1
              ? 'The recipient is shielded. The source address and amount are public.'
              : 'The recipients are shielded. The source address and amount are public.'
        : facts.crossPoolAmountsPublic
        ? recipients.length == 1
              ? 'The recipient is shielded. Cross-pool amounts are public.'
              : 'The recipients are shielded. Cross-pool amounts are public.'
        : 'The recipient is shielded; the source privacy is not established here.';
    return Semantics(
      key: const ValueKey('verified-value-flow'),
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReviewActionAmount(action: facts.action, amountZat: amount),
          SizedBox(height: compact ? HazeSpacing.sm : HazeSpacing.lg),
          Semantics(
            key: const ValueKey('verified-value-source'),
            container: true,
            label:
                'From ${facts.source.accountLabel}, ${facts.source.amountLabel.toLowerCase()} ${formatZat(facts.source.selectedInputZat)}${facts.source.poolLabel == null ? '' : ', input pool ${facts.source.poolLabel}'}',
            child: ReviewRoute(
              compact: compact,
              source: facts.source.accountLabel,
              sourcePool: facts.source.poolLabel,
              sourceCaution: publicSource,
              destinations: [
                for (final (i, output) in destinations.indexed)
                  ReviewRouteNode(
                    label: recipients.isEmpty
                        ? facts.source.accountLabel
                        : recipients.length == 1
                        ? 'Recipient'
                        : 'Recipient ${i + 1}',
                    pool: output.poolLabel,
                  ),
              ],
            ),
          ),
          SizedBox(height: compact ? HazeSpacing.xs : HazeSpacing.md),
          ReviewValueBar(
            total: facts.source.selectedInputZat,
            segments: [
              for (final (i, output) in recipients.indexed)
                ReviewValueSegment(
                  label: recipients.length == 1
                      ? 'To recipient'
                      : 'Recipient ${i + 1} of ${recipients.length}',
                  amount: output.amountZat,
                  kind: ReviewSegmentKind.recipient,
                ),
              ReviewValueSegment(
                label: 'Network fee',
                amount: facts.networkFeeZat,
                kind: ReviewSegmentKind.fee,
                showLegend: facts.showFee,
              ),
              for (final (i, output) in retained.indexed)
                ReviewValueSegment(
                  label: retained.length == 1
                      ? 'Back to you'
                      : 'Back to you ${i + 1} of ${retained.length}',
                  amount: output.amountZat,
                  kind: ReviewSegmentKind.retained,
                ),
            ],
          ),
          if (retained.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'No change returned',
                key: ValueKey('verified-value-no-change'),
              ),
            ),
          SizedBox(height: compact ? HazeSpacing.xs : HazeSpacing.md),
          if (facts.showResult) ...[
            ReviewResultBox(
              compact: compact,
              title: resultTitle,
              message: resultBody,
              caution: publicRecipient || publicSource || publicRetained,
            ),
            SizedBox(height: compact ? HazeSpacing.xs : HazeSpacing.md),
          ],
          for (final (i, output) in recipients.indexed) ...[
            _Recipient(
              output: output,
              index: i,
              count: recipients.length,
              compact: compact,
            ),
            SizedBox(height: compact ? HazeSpacing.xs : HazeSpacing.sm),
          ],
          if (facts.externalDebitZat case final debit?)
            HazeFactRow(
              label: 'Total leaving ${facts.source.accountLabel}',
              valueChild: HazeAmountText(debit),
            ),
          HazeDetailsRow(
            label: 'Details for support',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HazeFactRow(
                  label: facts.source.amountLabel,
                  valueChild: HazeAmountText(facts.source.selectedInputZat),
                ),
                const SizedBox(height: HazeSpacing.md),
                for (final (i, output) in facts.outputs.indexed) ...[
                  Semantics(
                    label:
                        '${output.ownership == VerifiedOutputOwnership.retained ? 'Back to you' : 'Recipient ${recipients.indexOf(output) + 1}'}, ${formatZat(output.amountZat)}',
                    excludeSemantics: true,
                    child: Text(
                      output.ownership == VerifiedOutputOwnership.retained
                          ? (retained.length == 1
                                ? 'Back to you'
                                : 'Back to you ${retained.indexOf(output) + 1} of ${retained.length}')
                          : 'Recipient ${recipients.indexOf(output) + 1}',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  if (output.poolLabel case final pool?)
                    Semantics(
                      label:
                          '${output.ownership == VerifiedOutputOwnership.retained ? 'Change pool' : 'Recipient pool'}, $pool',
                      excludeSemantics: true,
                      child: Text(pool),
                    ),
                  HazeAmountText(output.amountZat),
                  if (output.ownershipNote case final note?) Text(note),
                  if (output.address case final address?
                      when output.ownership == VerifiedOutputOwnership.retained)
                    HazeChunkedValue(
                      address,
                      semanticsLabel: 'Full address, $address',
                    ),
                  if (output.memo case final memo?) ...[
                    const Text('Raw memo bytes'),
                    HazeChunkedValue(
                      memo.rawHex,
                      key: ValueKey('verified-value-output-memo-bytes-$i'),
                      semanticsLabel: 'Raw memo bytes, ${memo.rawHex}',
                    ),
                  ],
                  const SizedBox(height: HazeSpacing.md),
                ],
                ?supportDetails,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Recipient extends StatelessWidget {
  const _Recipient({
    required this.output,
    required this.index,
    required this.count,
    required this.compact,
  });
  final VerifiedValueOutput output;
  final int index, count;
  final bool compact;
  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    child: Column(
      key: ValueKey('verified-value-output-$index'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                key: ValueKey('verified-value-output-summary-$index'),
                label:
                    '${count == 1 ? 'To recipient' : 'Recipient ${index + 1} of $count'}, ${formatZat(output.amountZat)}',
                excludeSemantics: true,
                child: Text(
                  count == 1
                      ? 'To recipient'
                      : 'Recipient ${index + 1} of $count',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
              if (output.poolLabel case final pool?)
                Semantics(
                  key: ValueKey('verified-value-output-pool-$index'),
                  label: 'Recipient pool, $pool',
                  excludeSemantics: true,
                  child: Text(
                    pool,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
            ],
          )
        else ...[
          Semantics(
            key: ValueKey('verified-value-output-summary-$index'),
            label:
                '${count == 1 ? 'To recipient' : 'Recipient ${index + 1} of $count'}, ${formatZat(output.amountZat)}',
            excludeSemantics: true,
            child: Text(
              count == 1 ? 'To recipient' : 'Recipient ${index + 1} of $count',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          if (output.poolLabel case final pool?)
            Semantics(
              key: ValueKey('verified-value-output-pool-$index'),
              label: 'Recipient pool, $pool',
              excludeSemantics: true,
              child: Text(pool, style: Theme.of(context).textTheme.labelSmall),
            ),
        ],
        if (output.ownershipNote case final note?) Text(note),
        if (output.address case final address?)
          Container(
            key: ValueKey('verified-value-output-address-$index'),
            margin: const EdgeInsets.only(top: 6),
            padding: EdgeInsets.all(compact ? 8 : 12),
            decoration: BoxDecoration(
              color: context.groupedSurface,
              borderRadius: BorderRadius.circular(12),
            ),
            child: HazeChunkedValue(
              address,
              semanticsLabel: 'Full address, $address',
            ),
          ),
        if (output.memo case final memo?)
          Semantics(
            label: 'Message, ${memo.displayText}',
            excludeSemantics: true,
            child: Container(
              margin: const EdgeInsets.only(top: 8),
              padding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: compact ? 6 : 8,
              ),
              decoration: BoxDecoration(
                color: context.groupedSurface,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(memo.displayText, textDirection: TextDirection.ltr),
            ),
          ),
      ],
    ),
  );
}
