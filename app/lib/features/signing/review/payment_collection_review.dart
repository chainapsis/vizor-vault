import 'review_exposure.dart';
import 'review_pool_flow.dart';
import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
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
import 'review_details_components.dart'
    show ReviewInputAddressBadge, ReviewInputAddressKind;
import 'review_presentation.dart';
import 'payment_details_screen.dart';
import 'review_action_amount.dart';
import 'review_inline_warnings.dart';
import 'review_layout.dart';
import 'sapling_payment_chip.dart';
import 'signing_intent_review.dart'
    show SigningIntentReview, ReviewMessageRow, reviewExpiryWarning;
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
              output.role.paysRecipient ||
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

  // Keep the full payment amount, including claims checked at signing.
  String _paymentDestinations(List<SpendOutput> payments) {
    final count = payments
        .where((o) => o.role == SpendOutputRole.externalPayment)
        .length;
    if (count == payments.length) return ScreenCopy.recipients(count);
    final own = payments.length - count == 1
        ? 'your own address'
        : 'your own addresses';
    if (count == 0) return own;
    final recipients = count == 1
        ? '1 recipient'
        : ScreenCopy.recipients(count);
    return '$recipients and $own';
  }

  Widget _transactionRow(int index, NativeSigningRoundMember member) {
    final spend = member.review.review;
    final payments = spend.paymentDestinations.toList();
    final outgoing = payments
        .where((output) => output.role.paysRecipient)
        .toList();
    final move = outgoing.isEmpty;
    // Change is not a payment. For a pure move, show the owned destinations
    // instead of dropping the member or attributing it to another transaction.
    final destinations = !move
        ? outgoing
        : spend.isShieldedSaplingMove || payments.isEmpty
        ? spend.outputs.where((o) => o.amountZat > 0).toList()
        : payments;
    final amount = member.amounts.destinationZat;
    final destination = destinations.length == 1
        ? compactReviewAddress(destinations.single.address)
        : move
        ? '${destinations.length} owned outputs'
        : _paymentDestinations(outgoing);
    final fee = formatReviewZecAmount(spend.feeZat);
    final pools = destinations.map((o) => o.pool).toSet();
    final transparent = pools.contains(SpendPool.transparent);
    final alsoOwned = !move && payments.length > outgoing.length;
    return NavRow(
      identifier: VaultSemanticIds.reviewOutputSummary(index),
      title: move
          ? 'Transaction ${index + 1} · To this vault'
          : 'Transaction ${index + 1}',
      subtitle: alsoOwned
          ? 'Fee $fee · $destination · ${payments.length - outgoing.length} to this vault'
          : 'Fee $fee · $destination',
      trailing: round.network.amount(amount),
      trailingBelow: pools.isEmpty
          ? null
          : PoolBadge(
              shielded: !transparent,
              label: pools.length == 1
                  ? reviewSourceName(
                      pools.single,
                      reviewTransparentOutputFunding(destinations),
                    )
                  : transparent
                  ? ScreenCopy.mixed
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
              memberCoinFunding: member.coinFunding,
              memberAmounts: member.amounts,
              showOwnedPaymentRecipient: true,
              accountName: accountName,
              walletName: walletName,
              isPassphraseWallet: isPassphraseWallet,
              onOpenDetails: () => openPage(
                (back) => PaymentDetailsScreen(
                  review: spend,
                  coinFunding: member.coinFunding,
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

  Widget _recipientRow(
    int index,
    SpendOutput output,
    int count, {
    required int recipientNumber,
    required bool includesOwn,
  }) {
    final owned = output.role == SpendOutputRole.ownedExternalPayment;
    // A claimed own post-quantum address; signing proves the claim.
    final claimedOwn = output.role == SpendOutputRole.claimedOwnPayment;
    final postQuantum = output.addressKind == SpendAddressKind.quantumSafe;
    return NavRow(
      identifier: VaultSemanticIds.reviewOutputSummary(index),
      title: owned
          ? 'To this vault'
          : claimedOwn
          ? ScreenCopy.toOwnAddress
          : 'Recipient $recipientNumber',
      subtitle: compactReviewAddress(output.address),
      trailingBelow: postQuantum
          ? const ReviewInputAddressBadge(
              kind: ReviewInputAddressKind.postQuantum,
            )
          : PoolBadge(
              shielded: output.pool != SpendPool.transparent,
              label: reviewPoolName(output.pool),
            ),
      trailing: round.network.amount(output.amountZat),
      onTap: () => openPage(
        (back) => _PaymentCollectionItem(
          title: includesOwn
              ? 'Payment ${index + 1} of $count'
              : 'Recipient $recipientNumber of $count',
          onBack: back,
          content: [
            AmountHero(
              amount: formatReviewZecAmount(output.amountZat),
              unit: reviewUnit(round.network),
            ),
            const SizedBox(height: 24),
            PayeeCard(
              kind: owned
                  ? ScreenCopy.verifiedThisAccount
                  : claimedOwn
                  ? ScreenCopy.paymentToOwnAddress
                  : postQuantum
                  ? ScreenCopy.postQuantumAddress
                  : output.addressKind == SpendAddressKind.tex
                  ? ScreenCopy.texAddress
                  : output.pool == SpendPool.transparent
                  ? ScreenCopy.transparentAddress
                  : ScreenCopy.shieldedAddress,
              address: output.address,
              transparentAlias: output.transparentAlias,
              transparent: output.pool == SpendPool.transparent,
              postQuantum: postQuantum,
              addressIdentifier: VaultSemanticIds.reviewOutputAddress(index),
            ),
            if (claimedOwn) ...[
              sectionGap,
              const Note(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
            ],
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
  Widget build(BuildContext context) => ReviewCurrency(
    network: round.network,
    child: Builder(builder: _build),
  );
  Widget _build(BuildContext context) {
    final members = round.members
        .map((member) => member.review.review)
        .toList();
    final batch = kind == CollectionReviewKind.transactions;
    final outputs = [
      for (final member in members) ...member.paymentDestinations,
    ];
    final hasClaimedOwn = outputs.any(
      (o) => o.role == SpendOutputRole.claimedOwnPayment,
    );
    final hasSelfPayment =
        (batch && members.any((m) => m.paymentDestinations.isEmpty)) ||
        outputs.any((o) => o.role == SpendOutputRole.ownedExternalPayment);
    final publicCount = outputs
        .where((o) => o.pool == SpendPool.transparent)
        .length;
    final exposure = reviewExposure(members, round: round);
    final links = <Widget>[];
    if (batch) {
      for (final (index, member) in round.members.indexed) {
        links.add(_transactionRow(index, member));
      }
    } else {
      var recipientNumber = 0;
      for (final (index, output) in outputs.indexed) {
        if (output.role == SpendOutputRole.externalPayment) recipientNumber++;
        links.add(
          _recipientRow(
            index,
            output,
            outputs.length,
            recipientNumber: recipientNumber,
            includesOwn: hasSelfPayment || hasClaimedOwn,
          ),
        );
      }
    }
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
              amountZat: round.presentation.headlineZat,
              centered: true,
              caption:
                  hasSelfPayment && round.hasExternalPayment && !hasClaimedOwn
                  ? 'To other recipients'
                  : batch
                  ? 'in ${members.length} separate transactions'
                  : hasSelfPayment
                  ? '${outputs.length} payments'
                  : 'to ${_paymentDestinations(outputs)}',
            ),
          ),
        ],
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null) const SizedBox(height: 24),
        if (exposure != null) ...[Note.caution(exposure), sectionGap],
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
                value: round.network.amount(round.feeZat),
              ),
              warning: round.feeAboveStandard
                  ? const NetworkFeeWarning()
                  : null,
            ),
            if (!batch)
              ReviewFactWithWarning(
                fact: DetailRow(
                  label: ScreenCopy.change,
                  // A payment collection has exactly one member.
                  value: round.network.amount(
                    round.members.single.amounts.changeZat,
                  ),
                ),
                warning: round.changeIndexUnusual
                    ? const ChangeIndexUnusualWarning()
                    : null,
              ),
            if (reviewExpiryWarning(members) case final expiry?)
              DetailRow(label: ScreenCopy.expiry, value: expiry),
            ReviewFactWithWarning(
              fact: VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.reviewTotalDebit,
                child: DetailRow(
                  label: 'Total leaving',
                  value: round.network.amount(round.totalLeavingZat),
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
        // Signing proves only the post-quantum outputs claimed as this vault's.
        if (hasClaimedOwn) ...[
          sectionGap,
          const Note(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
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
