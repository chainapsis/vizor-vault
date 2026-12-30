import 'review_exposure.dart';
import '../../../core/design/widgets/review_currency.dart';
import '../../../core/design/widgets/vault_identity.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import 'review_presentation.dart';
import 'review_inline_warnings.dart';
import 'review_layout.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import 'review_pool_flow.dart';
import 'owned_move_presentation.dart';
import 'signing_intent_review.dart'
    show reviewMoveMemoRows, reviewExpiryWarning;
import '../../../core/l10n/vault_l10n.dart';

enum SpecialRequestKind {
  vote,
  shielding,
  migration,
  saplingToIronwood,
  saplingConsolidation;

  String get title => switch (this) {
    vote => l10n.signVote,
    shielding => l10n.shieldFunds,
    migration || saplingToIronwood => l10n.moveToIronwood,
    saplingConsolidation => l10n.moveSaplingFunds,
  };

  bool get isSaplingMove =>
      this == saplingToIronwood || this == saplingConsolidation;

  static SpecialRequestKind? fromRound(NativeSigningRoundReview? round) {
    if (round == null) return null;
    if (round.voting != null) return vote;
    if (!round.isPayment) return null;
    if (round.members.length == 1 && round.allMembersShielding) {
      return shielding;
    }
    if (round.members.length != 1) return null;
    final review = round.members.single.review.review;
    if (review.orchardToIronwoodOutput != null) return migration;
    if (!review.isShieldedSaplingMove ||
        review.poolBalances.any(
          (pool) => pool.pool != SpendPool.sapling && pool.inputZat > 0,
        )) {
      return null;
    }
    final destinations = review.outputs
        .where((output) => output.amountZat > 0)
        .map((output) => output.pool)
        .toSet();
    if (destinations.length != 1) return null;
    return switch (destinations.single) {
      SpendPool.ironwood => saplingToIronwood,
      SpendPool.sapling => saplingConsolidation,
      _ => null,
    };
  }
}

/// Presentation of immutable native round facts. This widget neither admits
/// a transaction nor controls the native approval lease.
class SpecialRequestReview extends StatelessWidget {
  const SpecialRequestReview({
    super.key,
    required this.kind,
    required this.round,
    required this.walletName,
    required this.openDetails,
    this.accountAvatar,
    this.connectionWarning,
    this.isPassphraseWallet = false,
  });

  final SpecialRequestKind kind;
  final NativeSigningRoundReview round;
  final String walletName;
  final Widget? accountAvatar;
  final Widget? connectionWarning;
  final VoidCallback openDetails;
  final bool isPassphraseWallet;

  @override
  Widget build(BuildContext context) {
    final vote = round.voting;
    final unit = round.network == SpendNetwork.testnet ? 'TAZ' : 'ZEC';
    if (vote != null) {
      return SigningReviewLayout(
        value: Semantics(
          key: const ValueKey('review-action-amount'),
          label:
              '${ScreenCopy.votingPower} ${formatReviewZecAmount(vote.delegatedAmountZat)} $unit',
          excludeSemantics: true,
          child: AmountHero(
            amount: formatReviewZecAmount(vote.delegatedAmountZat),
            unit: unit,
          ),
        ),
        warnings: [
          ?connectionWarning,
          if (connectionWarning == null) const SizedBox(height: 24),
        ],
        keyRows: [
          Section(
            children: [
              DetailRow(
                label: l10n.votingKeyFromVizorWallet,
                below: AddressBlock(
                  vote.hotkeyAddress,
                  semanticsLabel: ScreenCopy.delegationRecipientSemantics(
                    vote.hotkeyAddress,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Note(ScreenCopy.noFundsSent, tone: NoteTone.ok),
          sectionGap,
          Section(
            footer: ScreenCopy.snapshotFromWallet,
            children: [
              DetailRow(
                label: l10n.accountLabel,
                crossAxisAlignment: WrapCrossAlignment.center,
                valueContent: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (accountAvatar != null) ...[
                      accountAvatar!,
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: VaultIdentityValue(
                        inheritNameStyle: true,
                        fallbackName: walletName,
                      ),
                    ),
                  ],
                ),
              ),
              if (round.network == SpendNetwork.testnet)
                DetailRow(
                  label: l10n.networkLabel,
                  value: ScreenCopy.zcashTestnet,
                ),
              DetailRow(
                label: ScreenCopy.votingRoundLabel,
                value: vote.roundName,
              ),
              DetailRow(
                label: ScreenCopy.snapshotHeight,
                value: formatBlockHeight(vote.snapshotHeight),
              ),
            ],
          ),
        ],
        details: ReviewDetailsEntry(
          child: DetailsLink(
            label: ScreenCopy.delegationDetails,
            identifier: VaultSemanticIds.reviewDelegationDetails,
            onPressed: openDetails,
          ),
        ),
      );
    }

    final shielding = kind == SpecialRequestKind.shielding;
    final notes = shielding
        ? null
        : round.members.single.review.review.inputs
              .where(
                (input) =>
                    input.authorization == SpendInputAuthorization.required,
              )
              .length;
    final caption = switch (notes) {
      null => null,
      1 => l10n.notesInOneTransaction(1),
      _ => l10n.notesInOneTransaction(notes),
    };
    final amount = round.presentation.headlineZat;
    final spends = round.members.map((m) => m.review.review).toList();
    final compact = reviewProvesOwnedDestinations(spends);
    final stays = DetailRow(
      label: l10n.staysIn,
      crossAxisAlignment: WrapCrossAlignment.center,
      valueContent: VaultIdentityValue(
        inheritNameStyle: true,
        fallbackName: walletName,
      ),
    );
    final facts = <Widget>[
      ReviewFactWithWarning(
        fact: DetailRow(
          label: l10n.moves,
          mergeSemantics: false,
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          valueContent: ReviewPoolFlow(reviews: spends),
        ),
        warning: round.changeIndexUnusual
            ? const ChangeIndexUnusualWarning()
            : null,
      ),
      if (compact) stays,
      if (round.network == SpendNetwork.testnet)
        DetailRow(
          label: ScreenCopy.networkLabel,
          value: ScreenCopy.zcashTestnet,
        ),
      ...reviewMoveMemoRows(spends),
      ReviewFactWithWarning(
        fact: DetailRow(
          label: l10n.txFee,
          value: round.network.amount(round.feeZat),
        ),
        warning: round.feeAboveStandard ? const NetworkFeeWarning() : null,
      ),
      if (!compact) stays,
      if (reviewExpiryWarning(spends) case final expiry?)
        DetailRow(label: ScreenCopy.expiry, value: expiry),
      VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.reviewTotalDebit,
        child: DetailRow(
          label: l10n.totalLeaving,
          value: round.network.amount(round.totalLeavingZat),
          emphasis: true,
        ),
      ),
    ];
    return SigningReviewLayout(
      value: VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.reviewSource,
        child: Semantics(
          key: const ValueKey('review-action-amount'),
          excludeSemantics: true,
          label: [
            '${shielding ? ScreenCopy.youShield : ScreenCopy.youMove} ${formatReviewZecAmount(amount)} $unit',
            l10n.fromVault(walletName),
            if (round.network == SpendNetwork.testnet)
              ' · ${ScreenCopy.zcashTestnet}',
            ?caption,
          ].join('\n'),
          child: AmountHero(
            amount: formatReviewZecAmount(amount),
            unit: unit,
            verticalPadding: 24,
            caption: caption,
          ),
        ),
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null)
          SizedBox(
            height: kind == SpecialRequestKind.saplingToIronwood ? 8 : 24,
          ),
        if (reviewExposure(spends, round: round) case final message?) ...[
          Note(message, tone: NoteTone.warn),
          const SizedBox(height: 16),
        ],
      ],
      keyRows: [Section(children: facts)],
      details: ReviewDetailsEntry.transaction(onPressed: openDetails),
    );
  }
}
