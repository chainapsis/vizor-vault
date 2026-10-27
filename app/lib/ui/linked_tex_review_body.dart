import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/linked_tex_review.dart';
import '../data/spend_review.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'verified_value_flow.dart';
import 'review_route.dart';

/// Read-only presentation of one native-validated linked TEX payment pair.
class LinkedTexReviewBody extends StatelessWidget {
  const LinkedTexReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });

  final LinkedTexReview review;
  final AccountDisplayName accountName;
  final bool showSigningAccount;
  final String? detailsSemanticsIdentifier;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ReviewStepChips(count: 2),
        const SizedBox(height: HazeSpacing.xs),
        const Text(ScreenCopy.linkedPaymentSummary),
        const SizedBox(height: 12),
        VerifiedValueFlow(
          compact: !showSigningAccount,
          detailsSemanticsIdentifier: detailsSemanticsIdentifier,
          supportDetails: _Section(
            title: ScreenCopy.twoLinkedTransactions,
            children: [
              const Text(ScreenCopy.linkedTexDetail),
              const SizedBox(height: HazeSpacing.md),
              _Step(
                number: 1,
                title: ScreenCopy.fundTemporaryAddress,
                children: [
                  _Amount(
                    label: ScreenCopy.selectedIronwoodInput,
                    amount: review.fundingInputZat,
                  ),
                  _Amount(
                    label: ScreenCopy.temporaryOutput,
                    amount: review.ephemeralValueZat,
                  ),
                  _Amount(
                    label: ScreenCopy.fundingFee,
                    amount: review.fundingFeeZat,
                  ),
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
                title: ScreenCopy.payTexRecipient,
                children: [
                  _Amount(
                    label: ScreenCopy.temporaryInput,
                    amount: review.ephemeralValueZat,
                  ),
                  _Amount(
                    label: ScreenCopy.paymentFee,
                    amount: review.paymentFeeZat,
                  ),
                ],
              ),
              const SizedBox(height: HazeSpacing.md),
              HazeFactRow(
                label: ScreenCopy.expiresAtBlock,
                value: '${review.expiryHeight}',
              ),
              const Text(ScreenCopy.chainStatusUnavailable),
            ],
          ),
          facts: VerifiedValueFlowFacts(
            source: VerifiedValueSource(
              accountLabel: accountName.signingLabel,
              selectedInputZat: review.fundingInputZat,
              poolLabel: ScreenCopy.ironwood,
            ),
            outputs: [
              VerifiedValueOutput(
                ownership: VerifiedOutputOwnership.recipient,
                amountZat: review.recipientValueZat,
                poolLabel: ScreenCopy.transparent,
                address: review.recipientTexAddress,
              ),
              if (review.shieldedChangeZat > 0)
                VerifiedValueOutput(
                  ownership: VerifiedOutputOwnership.retained,
                  amountZat: review.shieldedChangeZat,
                  poolLabel: ScreenCopy.ironwood,
                  ownershipNote: ScreenCopy.backToAccountVerified(
                    accountName.signingLabel,
                  ),
                ),
            ],
            networkFeeZat: review.totalFeeZat,
            externalDebitZat: review.totalDebitZat,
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
            ScreenCopy.numberedStep(number, title),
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
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};
