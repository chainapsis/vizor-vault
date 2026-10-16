import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/spend_review.dart';
import '../data/transparent_operation_review.dart';
import '../data/review_memo.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'review_presentation.dart';
import 'review_memo_component.dart';

/// Read-only product presentation of a native-validated transparent operation.
class TransparentOperationReviewBody extends StatelessWidget {
  const TransparentOperationReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
  });

  final TransparentOperationReview review;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) {
    final shielding =
        review.presentationKind == TransparentOperationPresentation.shielding;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Amount(
            label: shielding ? 'Amount to shield' : 'Amount',
            amount: review.amountZat,
            headline: true,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: HazeSpacing.md),
            child: Center(child: Icon(Icons.arrow_downward_rounded)),
          ),
          if (shielding)
            _ShieldingDestination(accountName: accountName)
          else
            _Recipient(recipient: review.recipient!),
          const SizedBox(height: HazeSpacing.md),
          _Amount(label: 'Tx fee', amount: review.totalFeeZat),
          const SizedBox(height: HazeSpacing.xxl),
          _NotShownOnVizor(
            review: review,
            accountName: accountName,
            shielding: shielding,
          ),
          const SizedBox(height: HazeSpacing.lg),
          ExpansionTile(
            key: const ValueKey('transparent-operation-support-details'),
            internalAddSemanticForOnTap: true,
            tilePadding: EdgeInsets.zero,
            title: const Text('Details for support'),
            children: [_SupportDetails(review: review)],
          ),
        ],
      ),
    );
  }
}

class _Recipient extends StatelessWidget {
  const _Recipient({required this.recipient});

  final TransparentOperationRecipient recipient;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('To'),
      Text(switch (recipient.kind) {
        SpendAddressKind.unified => 'Unified address',
        SpendAddressKind.sapling => 'Sapling address',
        SpendAddressKind.transparent => 'Transparent address',
        SpendAddressKind.tex => 'TEX address',
      }, style: Theme.of(context).textTheme.headlineSmall),
      Text(compactReviewAddress(recipient.address)),
      const SizedBox(height: HazeSpacing.sm),
      ExpansionTile(
        key: const ValueKey('transparent-operation-full-address'),
        initiallyExpanded: true,
        internalAddSemanticForOnTap: true,
        tilePadding: EdgeInsets.zero,
        title: const Text('Full address'),
        children: [HazeChunkedValue(recipient.address)],
      ),
      if (recipient.memo case final memo?
          when memo.kind != ReviewMemoKind.empty) ...[
        const SizedBox(height: HazeSpacing.sm),
        ReviewMemoComponent(memo: memo),
      ],
      if (recipient.kind == SpendAddressKind.transparent ||
          recipient.kind == SpendAddressKind.tex)
        const Text('This recipient is public'),
    ],
  );
}

class _ShieldingDestination extends StatelessWidget {
  const _ShieldingDestination({required this.accountName});

  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('To'),
      Text(
        '${accountName.signingLabel} · Shielded balance',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const Text('These funds stay with you.'),
    ],
  );
}

class _NotShownOnVizor extends StatelessWidget {
  const _NotShownOnVizor({
    required this.review,
    required this.accountName,
    required this.shielding,
  });

  final TransparentOperationReview review;
  final AccountDisplayName accountName;
  final bool shielding;

  @override
  Widget build(BuildContext context) => _Section(
    title: 'Not shown on Vizor',
    children: [
      if (shielding) ...[
        _Amount(label: 'Stays with you', amount: review.amountZat),
        Text('In ${accountName.signingLabel} · verified by this phone'),
        for (final output in review.ownedInternalOutputs)
          Text('Destination pool · ${_poolLabel(output.pool)}'),
      ] else if (review.ownedInternalOutputs.isEmpty)
        const Text('No change returned')
      else
        for (final (index, output) in review.ownedInternalOutputs.indexed) ...[
          _Amount(
            label:
                review.ownedInternalOutputs.length == 1
                    ? 'Change'
                    : 'Change ${index + 1} of ${review.ownedInternalOutputs.length}',
            amount: output.amountZat,
          ),
          Text('Back to ${accountName.signingLabel} · verified by this phone'),
          Text('Output pool · ${_poolLabel(output.pool)}'),
          if (index != review.ownedInternalOutputs.length - 1)
            const SizedBox(height: HazeSpacing.sm),
        ],
      const SizedBox(height: HazeSpacing.md),
      _Amount(
        key: const ValueKey('transparent-operation-total-debit'),
        label: 'Total leaving ${accountName.signingLabel}',
        amount: review.totalDebitZat,
      ),
      Text(
        shielding
            ? 'Only the Tx fee leaves this account.'
            : 'Includes the Tx fee.',
      ),
      const SizedBox(height: HazeSpacing.md),
      HazeFactRow(
        label: 'Signing with',
        value: '${accountName.signingLabel} · ${_networkLabel(review.network)}',
      ),
    ],
  );
}

class _SupportDetails extends StatelessWidget {
  const _SupportDetails({required this.review});

  final TransparentOperationReview review;

  @override
  Widget build(BuildContext context) {
    if (review.presentationKind ==
        TransparentOperationPresentation.linkedPayment) {
      final parent = review.transactions.first;
      final child = review.transactions.last;
      return _Section(
        title: 'Two linked transactions',
        children: [
          const Text(
            'The second transaction spends the temporary output created by the first. Both must stay together.',
          ),
          const SizedBox(height: HazeSpacing.md),
          _TransactionDetails(
            number: 1,
            title: 'Create temporary output',
            transaction: parent,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: HazeSpacing.sm),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Icon(Icons.arrow_downward_rounded, size: 20),
            ),
          ),
          _TransactionDetails(
            number: 2,
            title: 'Complete payment',
            transaction: child,
          ),
        ],
      );
    }
    return _Section(
      title:
          review.presentationKind == TransparentOperationPresentation.shielding
              ? 'Shielding transaction'
              : 'Payment transaction',
      children: [
        _TransactionDetails(transaction: review.transactions.single),
        if (review.presentationKind ==
            TransparentOperationPresentation.shielding) ...[
          const SizedBox(height: HazeSpacing.md),
          for (final output in review.ownedInternalOutputs)
            HazeFactRow(
              label: 'Shielded output',
              value:
                  '${formatReviewZecAmount(output.amountZat)} ZEC · ${_poolLabel(output.pool)}',
            ),
        ],
      ],
    );
  }
}

class _TransactionDetails extends StatelessWidget {
  const _TransactionDetails({
    required this.transaction,
    this.number,
    this.title,
  });

  final TransparentOperationTransaction transaction;
  final int? number;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final title?) ...[
          Text(
            number == null ? title : '$number. $title',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: HazeSpacing.sm),
        ],
        if (transaction.transparentInputCount > 0)
          HazeFactRow(
            label: 'Transparent inputs',
            value: '${transaction.transparentInputCount}',
          ),
        if (transaction.shieldedInputCount > 0)
          HazeFactRow(
            label: 'Shielded inputs',
            value: '${transaction.shieldedInputCount}',
          ),
        if (transaction.temporaryOutputZat > 0)
          _Amount(
            label: 'Temporary output',
            amount: transaction.temporaryOutputZat,
          ),
        if (transaction.temporaryInputZat > 0)
          _Amount(
            label: 'Temporary input',
            amount: transaction.temporaryInputZat,
          ),
        _Amount(label: 'Transaction fee', amount: transaction.feeZat),
        HazeFactRow(
          label: 'Expires at block',
          value: '${transaction.expiryHeight}',
        ),
      ],
    );
    if (title == null) return content;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: BorderDirectional(
          start: BorderSide(color: Theme.of(context).dividerColor, width: 2),
        ),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: HazeSpacing.md),
        child: content,
      ),
    );
  }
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
    if (headline) {
      final text = formatReviewZecAmount(amount);
      final parts = text.split('.');
      final largeText = MediaQuery.textScalerOf(context).scale(16) >= 24;
      final style =
          largeText
              ? Theme.of(context).textTheme.headlineSmall
              : HazeType.amount;
      return Semantics(
        label: '$label, $text ZEC',
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            const SizedBox(height: HazeSpacing.xxs),
            Wrap(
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
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HazeSpacing.xxs),
      child: HazeFactRow(
        label: label,
        valueChild: HazeAmountText(amount, style: HazeType.value),
      ),
    );
  }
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
