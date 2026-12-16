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
import 'signing_intent_review.dart'
    show
        SigningIntentReview,
        ReviewMessageRow,
        reviewMemoRows,
        reviewExpiryFacts;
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
    if (members.any((member) => member.scope is! SingleSpendScope)) {
      return null;
    }
    if (members.length > 1) {
      // One row per independent transaction, even when the number of
      // destinations varies. Shielding retains its net-increase review.
      return round.allMembersShielding ? null : transactions;
    }
    final spend = members.single;
    if (spend.paymentDestinations.length > 1 &&
        spend.paymentDestinations.every(
          (output) =>
              output.role == SpendOutputRole.externalPayment ||
              (spend.hasSaplingSpends && output.pool == SpendPool.transparent),
        )) {
      return payments;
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

  Widget _transactionRow(int index, NativeSigningRoundMember member) {
    final spend = member.review.review;
    final payments = spend.paymentDestinations.toList();
    final external = payments
        .where((output) => output.role == SpendOutputRole.externalPayment)
        .toList();
    final move = external.isEmpty;
    // Change is not a payment. For a pure move, show the owned destinations
    // instead of dropping the member or attributing it to another transaction.
    final destinations = !move
        ? external
        : spend.isShieldedSaplingMove || payments.isEmpty
        ? spend.outputs.where((o) => o.amountZat > 0).toList()
        : payments;
    final amount = destinations.fold<int>(0, (sum, o) => sum + o.amountZat);
    final destination = destinations.length == 1
        ? compactReviewAddress(destinations.single.address)
        : move
        ? '${destinations.length} owned outputs'
        : ScreenCopy.recipients(destinations.length);
    final fee = formatReviewZecAmount(spend.feeZat);
    final pools = destinations.map((o) => o.pool).toSet();
    final transparent = pools.contains(SpendPool.transparent);
    final alsoOwned = !move && payments.length > external.length;
    return NavRow(
      identifier: VaultSemanticIds.reviewOutputSummary(index),
      title: move
          ? 'Transaction ${index + 1} · To this vault'
          : 'Transaction ${index + 1}',
      subtitle: alsoOwned
          ? 'Fee $fee · $destination · ${payments.length - external.length} to this vault'
          : 'Fee $fee · $destination',
      trailing: formatZat(amount),
      trailingBelow: pools.isEmpty
          ? null
          : PoolBadge(
              shielded: !transparent,
              label: pools.length == 1
                  ? _poolName(pools.single)
                  : transparent
                  ? 'Mixed'
                  : 'Shielded',
            ),
      onTap: () => openPage(
        (back) => _PaymentCollectionItem(
          title: 'Transaction ${index + 1} of ${round.members.length}',
          onBack: back,
          content: [
            SigningIntentReview(
              amountZat: amount,
              action: move ? ScreenCopy.youMove : ScreenCopy.youSend,
              review: spend,
              terminalChangeIndexUnusual: member.changeIndexUnusual,
              showOwnedPaymentRecipient: true,
              accountName: accountName,
              walletName: walletName,
              isPassphraseWallet: isPassphraseWallet,
              detailsContent: const SizedBox.shrink(),
              onOpenDetails: (_) => openPage(
                (back) => PaymentDetailsScreen(
                  review: spend,
                  account: walletName ?? ScreenCopy.walletLabel,
                  isPassphraseWallet: isPassphraseWallet,
                  moveZat: move && payments.isEmpty ? amount : null,
                  onBack: back,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _recipientRow(int index, SpendOutput output, int count) {
    final owned = output.role == SpendOutputRole.ownedExternalPayment;
    return NavRow(
      identifier: VaultSemanticIds.reviewOutputSummary(index),
      title: owned ? 'To this vault' : 'Recipient ${index + 1}',
      subtitle: compactReviewAddress(output.address),
      trailingBelow: PoolBadge(
        shielded: output.pool != SpendPool.transparent,
        label: _poolName(output.pool),
      ),
      trailing: formatZat(output.amountZat),
      onTap: () => openPage(
        (back) => _PaymentCollectionItem(
          title: '${owned ? 'Payment' : 'Recipient'} ${index + 1} of $count',
          onBack: back,
          content: [
            AmountHero(
              amount: formatReviewZecAmount(output.amountZat),
              unit: reviewAmountUnit,
            ),
            const SizedBox(height: 24),
            PayeeCard(
              kind: owned
                  ? ScreenCopy.verifiedThisAccount
                  : output.addressKind == SpendAddressKind.tex
                  ? ScreenCopy.texAddress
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
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final members = round.members
        .map((member) => member.review.review)
        .toList();
    final batch = kind == CollectionReviewKind.transactions;
    final outputs = [
      for (final member in members) ...member.paymentDestinations,
    ];
    final hasSelfPayment =
        (batch && members.any((m) => m.paymentDestinations.isEmpty)) ||
        outputs.any((o) => o.role == SpendOutputRole.ownedExternalPayment);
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
      (member) =>
          member.transparentInputs.isNotEmpty ||
          member.internalOutputs.any((o) => o.pool == SpendPool.transparent),
    );
    final crossPool = members.any(
      (member) =>
          member.poolBalances.where((entry) => entry.netZat != 0).length > 1,
    );
    final change = members
        .expand((member) => member.internalOutputs)
        .fold<int>(0, (sum, output) => sum + output.amountZat);
    final privacy = switch ((round.hasExternalPayment, publicInputs)) {
      (true, true) => ScreenCopy.publicInputPrivacy,
      (true, false) => ScreenCopy.crossPoolPrivacy,
      (false, true) => ScreenCopy.retainedPublicInputPrivacy,
      (false, false) => ScreenCopy.retainedCrossPoolPrivacy,
    };
    final links = <Widget>[
      if (batch)
        for (final (index, member) in round.members.indexed)
          _transactionRow(index, member)
      else
        for (final (index, output) in outputs.indexed)
          _recipientRow(index, output, outputs.length),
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
                  : round.allMembersInternalMove
                  ? round.internalOutputZat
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
        ],
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null) const SizedBox(height: 24),
        if (recipientPrivacyCaution != null || publicInputs || crossPool) ...[
          VaultCautionCard(text: recipientPrivacyCaution ?? privacy),
          sectionGap,
        ],
      ],
      keyRows: [
        Section(children: links),
        sectionGap,
        Section(
          children: [
            if (round.network == SpendNetwork.testnet)
              const DetailRow(
                label: ScreenCopy.networkLabel,
                value: ScreenCopy.zcashTestnet,
              ),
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
            ...reviewMemoRows(members, identify: true),
            for (final fact in reviewExpiryFacts(members))
              DetailRow(label: fact.label, value: fact.value),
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
      details: ReviewDetailsEntry.transaction(onPressed: openDetails),
    );
  }
}

class _PaymentCollectionItem extends StatelessWidget {
  const _PaymentCollectionItem({
    required this.title,
    required this.content,
    required this.onBack,
  });

  final String title;
  final List<Widget> content;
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
    title: title,
    headingGap: 8,
    content: content,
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
