import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/spend_review.dart';
import '../data/transparent_operation_review.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';
import 'review_route.dart';

/// Read-only product presentation of a native-validated transparent operation.
class TransparentOperationReviewBody extends StatelessWidget {
  const TransparentOperationReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });

  final TransparentOperationReview review;
  final AccountDisplayName accountName;
  final bool showSigningAccount;
  final String? detailsSemanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final shielding =
        review.presentationKind == TransparentOperationPresentation.shielding;
    final transparentInputsOnly = review.transactions.every(
      (transaction) =>
          transaction.transparentInputCount > 0 &&
          transaction.shieldedInputCount == 0,
    );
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
          if (review.transactions.length > 1) ...[
            const ReviewStepChips(count: 2),
            const SizedBox(height: HazeSpacing.xs),
            const Text(ScreenCopy.linkedPaymentSummary),
            const SizedBox(height: 12),
          ],
          VerifiedValueFlow(
            compact: !showSigningAccount,
            detailsSemanticsIdentifier: detailsSemanticsIdentifier,
            supportDetails: _SupportDetails(review: review),
            facts: VerifiedValueFlowFacts(
              source: VerifiedValueSource(
                accountLabel: accountName.signingLabel,
                poolLabel: shielding && transparentInputsOnly
                    ? _poolLabel(SpendPool.transparent)
                    : null,
                selectedInputZat: validatedValueIn,
                amountLabel: ScreenCopy.spendingFrom,
                hasPublicInputs: review.transactions.any(
                  (t) => t.transparentInputCount > 0,
                ),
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
                  ),
                for (final output in review.ownedInternalOutputs)
                  VerifiedValueOutput(
                    ownership: VerifiedOutputOwnership.retained,
                    amountZat: output.amountZat,
                    poolLabel: _poolLabel(output.pool),
                    ownershipNote: shielding
                        ? ScreenCopy.inAccountVerified(accountName.signingLabel)
                        : ScreenCopy.backToAccountVerified(
                            accountName.signingLabel,
                          ),
                  ),
              ],
              networkFeeZat: review.totalFeeZat,
              externalDebitZat: review.totalDebitZat,
              action: shielding ? ScreenCopy.shield : ScreenCopy.send,
            ),
          ),
          if (showSigningAccount) ...[
            const SizedBox(height: HazeSpacing.lg),
            HazeSurface(
              child: HazeFactRow(
                label: ScreenCopy.signingWith,
                value: ScreenCopy.accountAndNetwork(
                  accountName.signingLabel,
                  _networkLabel(review.network),
                ),
              ),
            ),
            const SizedBox(height: HazeSpacing.lg),
          ],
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
        title: ScreenCopy.twoLinkedTransactions,
        children: [
          const Text(ScreenCopy.linkedTransparentDetail),
          const SizedBox(height: HazeSpacing.md),
          _TransactionDetails(
            number: 1,
            title: ScreenCopy.createTemporaryOutput,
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
            title: ScreenCopy.completePayment,
            transaction: child,
          ),
        ],
      );
    }
    return _Section(
      title:
          review.presentationKind == TransparentOperationPresentation.shielding
          ? ScreenCopy.shieldingTransaction
          : ScreenCopy.paymentTransaction,
      children: [
        _TransactionDetails(transaction: review.transactions.single),
        if (review.presentationKind ==
            TransparentOperationPresentation.shielding) ...[
          const SizedBox(height: HazeSpacing.md),
          for (final output in review.ownedInternalOutputs)
            HazeFactRow(
              label: ScreenCopy.shieldedOutput,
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
            number == null ? title : ScreenCopy.numberedStep(number!, title),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: HazeSpacing.sm),
        ],
        if (transaction.transparentInputCount > 0)
          HazeFactRow(
            label: ScreenCopy.transparentInputs,
            value: '${transaction.transparentInputCount}',
          ),
        if (transaction.shieldedInputCount > 0)
          HazeFactRow(
            label: ScreenCopy.shieldedInputs,
            value: '${transaction.shieldedInputCount}',
          ),
        if (transaction.temporaryOutputZat > 0)
          _Amount(
            label: ScreenCopy.temporaryOutput,
            amount: transaction.temporaryOutputZat,
          ),
        if (transaction.temporaryInputZat > 0)
          _Amount(
            label: ScreenCopy.temporaryInput,
            amount: transaction.temporaryInputZat,
          ),
        _Amount(label: ScreenCopy.transactionFee, amount: transaction.feeZat),
        HazeFactRow(
          label: ScreenCopy.expiresAtBlock,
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
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};

String? _recipientPoolLabel(SpendAddressKind kind) => switch (kind) {
  SpendAddressKind.transparent ||
  SpendAddressKind.tex => ScreenCopy.transparent,
  SpendAddressKind.sapling => ScreenCopy.sapling,
  SpendAddressKind.unified => null,
};

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};
