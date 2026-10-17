import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/spend_review.dart';
import '../data/transparent_operation_review.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';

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
    final retainedTotal = review.ownedInternalOutputs.fold<int>(
      0,
      (sum, output) => sum + output.amountZat,
    );
    final validatedValueIn =
        review.amountZat + review.totalFeeZat + (shielding ? 0 : retainedTotal);
    final recipient = review.recipient;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VerifiedValueFlow(
            facts: VerifiedValueFlowFacts(
              source: VerifiedValueSource(
                accountLabel: accountName.signingLabel,
                selectedInputZat: validatedValueIn,
                amountLabel: 'Validated value in',
              ),
              outputs: [
                if (recipient != null)
                  VerifiedValueOutput(
                    ownership: VerifiedOutputOwnership.recipient,
                    amountZat: review.amountZat,
                    poolLabel: _recipientPoolLabel(recipient.kind),
                    address: recipient.address,
                    memo: recipient.memo == null
                        ? null
                        : VerifiedMemoFacts(
                            displayText: recipient.memo!.displayText,
                            rawHex: recipient.memo!.hex,
                          ),
                    visibilityNote:
                        recipient.kind == SpendAddressKind.transparent ||
                            recipient.kind == SpendAddressKind.tex
                        ? 'This recipient is public'
                        : null,
                  ),
                for (final (index, output)
                    in review.ownedInternalOutputs.indexed)
                  VerifiedValueOutput(
                    ownership: VerifiedOutputOwnership.retained,
                    amountZat: output.amountZat,
                    poolLabel: _poolLabel(output.pool),
                    label: shielding
                        ? review.ownedInternalOutputs.length == 1
                              ? 'Stays with you'
                              : 'Shielded output ${index + 1} of ${review.ownedInternalOutputs.length}'
                        : null,
                    ownershipNote: shielding
                        ? 'In ${accountName.signingLabel} · verified by this phone'
                        : 'Back to ${accountName.signingLabel} · verified by this phone',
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
              valueChild: HazeAmountText(
                output.amountZat,
                style: HazeType.value,
              ),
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

String _poolLabel(SpendPool pool) => switch (pool) {
  SpendPool.transparent => 'Transparent',
  SpendPool.sapling => 'Sapling',
  SpendPool.orchard => 'Orchard',
  SpendPool.ironwood => 'Ironwood',
};

String _recipientPoolLabel(SpendAddressKind kind) => switch (kind) {
  SpendAddressKind.transparent || SpendAddressKind.tex => 'Transparent',
  SpendAddressKind.sapling => 'Sapling',
  SpendAddressKind.unified => 'Unified receiver',
};

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => 'Zcash mainnet',
  SpendNetwork.testnet => 'Zcash testnet',
};
