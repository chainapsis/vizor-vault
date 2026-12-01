import 'package:material_ui/material_ui.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../core/review/linked_tex_review.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/vault_components.dart';
import 'verified_value_flow.dart';
import 'review_route.dart';
import 'review_details_components.dart';
import '../../../core/design/widgets/vault_icon.dart';

/// Read-only presentation of one native-validated linked TEX payment pair.
class LinkedTexReviewBody extends StatelessWidget {
  const LinkedTexReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.isPassphraseWallet = false,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });

  final LinkedTexReview review;
  final AccountDisplayName accountName;
  final bool isPassphraseWallet;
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
        const SizedBox(height: VaultSpacing.xs),
        const Text(ScreenCopy.linkedPaymentSummary),
        const SizedBox(height: 12),
        VerifiedValueFlow(
          showAccountName: false,
          compact: !showSigningAccount,
          detailsSemanticsIdentifier: detailsSemanticsIdentifier,
          supportDetails: _Section(
            title: ScreenCopy.twoLinkedTransactions,
            children: [
              const Text(ScreenCopy.linkedTexDetail),
              const SizedBox(height: VaultSpacing.md),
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
                padding: EdgeInsets.symmetric(vertical: VaultSpacing.sm),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: VaultIcon(VaultGlyph.arrowDown, size: 20),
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
              const SizedBox(height: VaultSpacing.md),
              VaultFactRow(
                label: ScreenCopy.expiryLabel(review.expiryHeight),
                value: ScreenCopy.expiryValue(review.expiryHeight),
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
                  ownershipNote: ScreenCopy.verifiedByPhone,
                ),
            ],
            networkFeeZat: review.totalFeeZat,
            externalDebitZat: review.totalDebitZat,
          ),
        ),
        if (showSigningAccount) ...[
          const SizedBox(height: VaultSpacing.lg),
          VaultSurface(
            child: ReviewSigningAccountFacts(
              accountLabel: accountName.signingLabel,
              networkLabel: _networkLabel(review.network),
              isPassphraseWallet: isPassphraseWallet,
            ),
          ),
          const SizedBox(height: VaultSpacing.lg),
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
  Widget build(BuildContext context) =>
      ReviewDetailsSection(title: title, children: children);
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
      padding: const EdgeInsetsDirectional.only(start: VaultSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            ScreenCopy.numberedStep(number, title),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: VaultSpacing.sm),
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
    padding: const EdgeInsets.symmetric(vertical: VaultSpacing.xxs),
    child: VaultFactRow(
      label: label,
      valueChild: VaultAmountText(amount, style: VaultType.value),
    ),
  );
}

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};
