import 'package:material_ui/material_ui.dart';

import '../data/account_display_name.dart';
import '../data/review.dart';
import '../data/spend_review.dart';
import 'app_theme.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'vault_components.dart';
import 'review_details_components.dart';
import 'review_route.dart';
import 'task_components.dart';
import 'verified_value_flow.dart';
import 'vault_icon.dart';

class IndependentBatchReviewBody extends StatelessWidget {
  const IndependentBatchReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.isPassphraseWallet = false,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });

  final IndependentBatchReview review;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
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
      const SizedBox(height: VaultSpacing.md),
      Text(
        ScreenCopy.transactionCount(review.items.length),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: VaultSpacing.sm),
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
        const SizedBox(height: VaultSpacing.md),
      ],
      VaultFactRow(
        label: ScreenCopy.networkFee,
        valueChild: VaultAmountText(review.totalFeeZat, style: VaultType.value),
      ),
      if (review.feeAboveStandard) const NetworkFeeWarning(),
      VaultFactRow(
        label: ScreenCopy.intentTotal,
        valueChild: VaultAmountText(
          review.totalDebitZat,
          style: VaultType.value,
        ),
      ),
      const SizedBox(height: VaultSpacing.lg),
      VaultDetailsRow(
        label: ScreenCopy.transactionDetails,
        reviewNavigation: true,
        leading: const VaultIcon(VaultGlyph.list),
        semanticsIdentifier: detailsSemanticsIdentifier,
        child: IndependentBatchTransactionDetails(
          review: review,
          accountName: accountName,
          isPassphraseWallet: isPassphraseWallet,
          showSigningAccount: showSigningAccount,
        ),
      ),
    ],
  );
}

/// The immutable per-transaction facts shown inside the existing details
/// sheet. It intentionally owns no route, approval, or aggregate review UI.
class IndependentBatchTransactionDetails extends StatelessWidget {
  const IndependentBatchTransactionDetails({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.isPassphraseWallet = false,
    this.showSigningAccount = false,
  });

  final IndependentBatchReview review;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
  final bool showSigningAccount;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, item) in review.items.indexed) ...[
        ReviewStepChips(count: review.items.length, ordinal: index),
        _BatchDetailFactRow.amount(
          label: ScreenCopy.recipientOrdinal(index + 1),
          amountZat: item.recipientZat,
        ),
        const Divider(height: 1),
        _BatchDetailFactRow.amount(
          label: ScreenCopy.transactionFee,
          amountZat: item.feeZat,
        ),
        const Divider(height: 1),
        _BatchDetailFactRow(
          label: ScreenCopy.expiryLabel(item.expiryHeight),
          value: ScreenCopy.expiryValue(item.expiryHeight),
        ),
        if (item.external['memo_kind'] == 'arbitrary') ...[
          const SizedBox(height: VaultSpacing.sm),
          const Text(ScreenCopy.rawMemoBytes),
          ReviewMemoBytes(rawHex: item.memoHex, outputIndex: index),
        ],
        if (index + 1 < review.items.length)
          const SizedBox(height: VaultSpacing.lg),
      ],
      if (showSigningAccount) ...[
        const SizedBox(height: VaultSpacing.lg),
        ReviewSigningAccountFacts(
          accountLabel: accountName.signingLabel,
          networkLabel: _networkLabel(review.network),
          isPassphraseWallet: isPassphraseWallet,
        ),
      ],
    ],
  );
}

class _BatchDetailFactRow extends StatelessWidget {
  const _BatchDetailFactRow({required this.label, required this.value})
    : amountZat = null;

  const _BatchDetailFactRow.amount({
    required this.label,
    required this.amountZat,
  }) : value = null;

  final String label;
  final String? value;
  final int? amountZat;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: VaultFactRow(
        label: label,
        labelStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: context.secondaryText,
          fontSize: 16,
          height: 22 / 16,
        ),
        value: value,
        valueStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: 16,
          height: 22 / 16,
        ),
        valueChild: amountZat == null
            ? null
            : VaultAmountText(
                amountZat!,
                style: VaultType.value.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 14,
                ),
                textAlign: TextAlign.end,
              ),
      ),
    ),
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
