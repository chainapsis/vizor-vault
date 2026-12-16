import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/review_memo.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../wallet/state/account_display_name_controller.dart';
import 'review_presentation.dart';
import 'payment_details_screen.dart';
import 'review_route.dart';
import 'review_layout.dart';
import 'sapling_payment_chip.dart';
import 'signing_intent_review.dart' show SigningIntentReview, ReviewMessageRow;
import '../../../core/design/widgets/vault_components.dart'
    show VaultCautionCard;
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

enum CollectionReviewKind {
  payments,
  transactions;

  static CollectionReviewKind? fromRound(NativeSigningRoundReview? round) {
    if (round == null || !round.isPayment || round.intermediates.isNotEmpty) {
      return null;
    }
    final members = round.members.map((member) => member.review.review);
    if (members.any(
      (member) =>
          member.scope is! SingleSpendScope ||
          member.paymentDestinations.isEmpty ||
          !member.paymentDestinations.every(
            (output) =>
                output.role == SpendOutputRole.externalPayment ||
                (member.hasSaplingSpends &&
                    output.pool == SpendPool.transparent),
          ),
    )) {
      return null;
    }
    if (members.length == 1 && members.single.paymentDestinations.length > 1) {
      return payments;
    }
    if (members.length > 1 &&
        members.every((member) => member.paymentDestinations.length == 1)) {
      return transactions;
    }
    return null;
  }

  String title(NativeSigningRoundReview round) => this == transactions
      ? 'Review ${round.members.length} transactions'
      : ScreenCopy.reviewPayment;
}

class PaymentCollectionReview extends StatelessWidget {
  const PaymentCollectionReview({
    super.key,
    required this.round,
    required this.kind,
    required this.openPage,
    required this.openDetails,
    this.connectionWarning,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.walletName,
    this.isPassphraseWallet = false,
  });

  final NativeSigningRoundReview round;
  final CollectionReviewKind kind;
  final void Function(Widget Function(VoidCallback)) openPage;
  final VoidCallback openDetails;
  final Widget? connectionWarning;
  final AccountDisplayName accountName;
  final String? walletName;
  final bool isPassphraseWallet;

  @override
  Widget build(BuildContext context) {
    final members = round.members
        .map((member) => member.review.review)
        .toList();
    final batch = kind == CollectionReviewKind.transactions;
    final outputs = [
      for (final member in members) ...member.paymentDestinations,
    ];
    final hasSelfPayment = outputs.any(
      (o) => o.role == SpendOutputRole.ownedExternalPayment,
    );
    final publicCount = outputs
        .where((output) => output.pool == SpendPool.transparent)
        .length;
    final recipientPrivacyCaution = ScreenCopy.recipientPrivacyCaution(
      publicCount,
      movesSaplingToIronwood: members.any(
        (member) => member.movesSaplingToIronwood,
      ),
    );
    final publicInputs = members.any(
      (member) => member.transparentInputs.isNotEmpty,
    );
    final crossPool = members.any(
      (member) =>
          member.poolBalances.where((entry) => entry.netZat != 0).length > 1,
    );
    final change = members
        .expand((member) => member.internalOutputs)
        .fold<int>(0, (sum, output) => sum + output.amountZat);
    final links = <Widget>[
      for (final (index, output) in outputs.indexed)
        NavRow(
          identifier: VaultSemanticIds.reviewOutputSummary(index),
          title: output.role == SpendOutputRole.ownedExternalPayment
              ? (batch
                    ? 'Transaction ${index + 1} · To this vault'
                    : 'To this vault')
              : batch
              ? 'Transaction ${index + 1}'
              : 'Recipient ${index + 1}',
          subtitle: batch
              ? 'Fee ${formatReviewZecAmount(members[index].feeZat)} · ${compactReviewAddress(output.address)}'
              : compactReviewAddress(output.address),
          trailingBelow: batch
              ? null
              : PoolBadge(
                  shielded: output.pool != SpendPool.transparent,
                  label: _poolName(output.pool),
                ),
          trailing: formatZat(output.amountZat),
          onTap: () => openPage(
            (back) => _PaymentCollectionItem(
              output: output,
              kind: kind,
              index: index,
              count: outputs.length,
              member: round.members[batch ? index : 0],
              accountName: accountName,
              walletName: walletName,
              isPassphraseWallet: isPassphraseWallet,
              openPage: openPage,
              onBack: back,
            ),
          ),
        ),
    ];
    return SigningReviewLayout(
      value: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if ((publicCount == 0 || publicCount == outputs.length) &&
              saplingPaymentChip(members) != null) ...[
            Align(child: saplingPaymentChip(members)!),
            const SizedBox(height: 8),
          ],
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewSource,
            child: ReviewActionAmount(
              action: round.hasExternalPayment
                  ? ScreenCopy.youSend
                  : ScreenCopy.youMove,
              amountZat: round.hasExternalPayment
                  ? round.externalOutgoingZat
                  : round.paymentOutputZat,
              centered: true,
              caption: hasSelfPayment && round.hasExternalPayment
                  ? 'To other recipients'
                  : batch
                  ? 'in ${members.length} separate transactions'
                  : hasSelfPayment
                  ? '${outputs.length} payments'
                  : 'to ${outputs.length} recipients',
            ),
          ),
          if (round.network == SpendNetwork.testnet)
            Text(
              ScreenCopy.zcashTestnet,
              textAlign: TextAlign.center,
              style: context.type.footnote,
            ),
        ],
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null) const SizedBox(height: 24),
        if (recipientPrivacyCaution != null || publicInputs || crossPool) ...[
          VaultCautionCard(
            text:
                recipientPrivacyCaution ??
                (publicInputs
                    ? ScreenCopy.publicInputPrivacy
                    : ScreenCopy.crossPoolPrivacy),
          ),
          sectionGap,
        ],
      ],
      keyRows: [
        Section(children: links),
        sectionGap,
        Section(
          children: [
            ReviewFactWithWarning(
              fact: DetailRow(
                label: batch ? 'Total fees' : 'Tx fee',
                value: formatZat(round.feeZat),
              ),
              warning: round.feeAboveStandard
                  ? const NetworkFeeWarning()
                  : null,
            ),
            if (!batch)
              ReviewFactWithWarning(
                fact: DetailRow(
                  label: ScreenCopy.change,
                  value: formatZat(change),
                ),
                warning: round.changeIndexUnusual
                    ? const ChangeIndexUnusualWarning()
                    : null,
              ),
            if (members.any((member) => member.expiryHeight == 0))
              const DetailRow(
                label: ScreenCopy.expiry,
                value: ScreenCopy.noExpiry,
              ),
            ReviewFactWithWarning(
              fact: VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.reviewTotalDebit,
                child: DetailRow(
                  label: 'Total leaving',
                  value: formatZat(round.totalLeavingZat),
                  emphasis: true,
                ),
              ),
              warning: batch && round.changeIndexUnusual
                  ? const ChangeIndexUnusualWarning()
                  : null,
            ),
          ],
        ),
        if (batch) ...[
          sectionGap,
          const Note('Sent separately. One can succeed while the other fails.'),
        ],
      ],
      details: ReviewDetailsEntry(
        child: DetailsLink(
          label: ScreenCopy.transactionDetails,
          identifier: VaultSemanticIds.reviewTransactionDetails,
          onPressed: openDetails,
        ),
      ),
    );
  }
}

class _PaymentCollectionItem extends StatelessWidget {
  const _PaymentCollectionItem({
    required this.output,
    required this.kind,
    required this.index,
    required this.count,
    required this.member,
    required this.accountName,
    required this.walletName,
    required this.isPassphraseWallet,
    required this.openPage,
    required this.onBack,
  });
  final SpendOutput output;
  final CollectionReviewKind kind;
  final int index, count;
  final NativeSigningRoundMember member;
  final AccountDisplayName accountName;
  final String? walletName;
  final bool isPassphraseWallet;
  final void Function(Widget Function(VoidCallback)) openPage;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the title bar, Back dock and one visible row.
    minimum: VaultTaskMinimum.withContent(context, 54),
    child: _page(),
  );

  StepScaffold _page() => StepScaffold(
    onBack: onBack,
    title:
        '${kind == CollectionReviewKind.payments ? (output.role == SpendOutputRole.ownedExternalPayment ? 'Payment' : 'Recipient') : 'Transaction'} ${index + 1} of $count',
    headingGap: 8,
    content: [
      if (kind == CollectionReviewKind.transactions)
        SigningIntentReview(
          amountZat: output.amountZat,
          action: output.role == SpendOutputRole.ownedExternalPayment
              ? ScreenCopy.youMove
              : ScreenCopy.youSend,
          review: member.review.review,
          terminalChangeIndexUnusual: member.changeIndexUnusual,
          showOwnedPaymentRecipient: true,
          accountName: accountName,
          walletName: walletName,
          isPassphraseWallet: isPassphraseWallet,
          detailsContent: const SizedBox.shrink(),
          onOpenDetails: (_) => openPage(
            (back) => PaymentDetailsScreen(
              review: member.review.review,
              account: walletName ?? ScreenCopy.walletLabel,
              isPassphraseWallet: isPassphraseWallet,
              onBack: back,
            ),
          ),
        )
      else ...[
        AmountHero(
          amount: formatReviewZecAmount(output.amountZat),
          unit: reviewAmountUnit,
        ),
        const SizedBox(height: 24),
        PayeeCard(
          kind: output.role == SpendOutputRole.ownedExternalPayment
              ? ScreenCopy.verifiedThisAccount
              : output.pool == SpendPool.transparent
              ? ScreenCopy.transparentAddress
              : ScreenCopy.shieldedAddress,
          address: output.address,
          transparent: output.pool == SpendPool.transparent,
          addressIdentifier: VaultSemanticIds.reviewOutputAddress(index),
        ),
        sectionGap,
        Section(
          children: [
            ReviewMessageRow(
              value: output.pool == SpendPool.transparent
                  ? ScreenCopy.noTransparentMemo
                  : output.memo?.kind == ReviewMemoKind.arbitrary
                  ? ScreenCopy.memoDataDetails
                  : output.memo?.decodedText ?? ScreenCopy.intentNone,
            ),
          ],
        ),
      ],
    ],
    actions: [
      VaultButton.secondary(label: 'Back to summary', onPressed: onBack),
    ],
  );
}

String _poolName(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => 'Sapling',
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};
