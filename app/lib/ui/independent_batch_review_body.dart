import 'package:flutter/material.dart';

import '../data/account_display_name.dart';
import '../data/review.dart';
import '../data/spend_review.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'review_route.dart';
import 'task_components.dart';
import 'verified_value_flow.dart';

class IndependentBatchReviewBody extends StatelessWidget {
  const IndependentBatchReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });

  final IndependentBatchReview review;
  final AccountDisplayName accountName;
  final bool showSigningAccount;
  final String? detailsSemanticsIdentifier;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ReviewActionAmount(
        action: ScreenCopy.send,
        amountZat: review.totalRecipientZat,
      ),
      const SizedBox(height: HazeSpacing.md),
      Text(
        ScreenCopy.transactionCount(review.items.length),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: HazeSpacing.sm),
      for (final (index, item) in review.items.indexed) ...[
        VerifiedRecipient(
          key: ValueKey('independent-batch-recipient-$index'),
          output: VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: item.recipientZat,
            poolLabel: _poolLabel(item.pool),
            address: item.external['address'] as String,
            memo:
                item.memoText == null &&
                    item.external['memo_kind'] != 'arbitrary'
                ? null
                : VerifiedMemoFacts(
                    displayText: item.memoText ?? ScreenCopy.memoDataDetails,
                    rawHex: item.memoHex,
                  ),
          ),
          index: index,
          semanticIndex: index,
          count: review.items.length,
          compact: !showSigningAccount,
          showAmountAndPool: true,
          asCard: true,
        ),
        const SizedBox(height: HazeSpacing.md),
      ],
      HazeFactRow(
        label: ScreenCopy.networkFee,
        valueChild: HazeAmountText(review.totalFeeZat, style: HazeType.value),
      ),
      HazeFactRow(
        label: ScreenCopy.totalLeaving(accountName.signingLabel),
        valueChild: HazeAmountText(review.totalDebitZat, style: HazeType.value),
      ),
      const SizedBox(height: HazeSpacing.lg),
      HazeDetailsRow(
        label: ScreenCopy.transactionDetails,
        reviewNavigation: true,
        leading: const Icon(Icons.format_list_bulleted_rounded),
        semanticsIdentifier: detailsSemanticsIdentifier,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showSigningAccount)
              HazeFactRow(
                label: ScreenCopy.signingWith,
                value: ScreenCopy.accountAndNetwork(
                  accountName.signingLabel,
                  _networkLabel(review.network),
                ),
              ),
            for (final (index, item) in review.items.indexed) ...[
              ReviewStepChips(count: review.items.length, ordinal: index),
              HazeFactRow(
                label: ScreenCopy.recipient,
                valueChild: HazeAmountText(
                  item.recipientZat,
                  style: HazeType.value,
                ),
              ),
              HazeFactRow(
                label: ScreenCopy.transactionFee,
                valueChild: HazeAmountText(item.feeZat, style: HazeType.value),
              ),
              HazeFactRow(
                label: ScreenCopy.expiresAtBlock,
                value: '${item.expiryHeight}',
              ),
              if (item.external['memo_kind'] == 'arbitrary') ...[
                const Text(ScreenCopy.rawMemoBytes),
                ReviewMemoBytes(rawHex: item.memoHex, outputIndex: index),
              ],
              if (index + 1 < review.items.length)
                const SizedBox(height: HazeSpacing.lg),
            ],
          ],
        ),
      ),
    ],
  );
}

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};

String _poolLabel(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};
