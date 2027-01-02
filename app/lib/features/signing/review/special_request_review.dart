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

enum SpecialRequestKind {
  vote,
  selfUpgrade,
  shielding,
  migration,
  saplingToIronwood,
  saplingConsolidation;

  String get title => switch (this) {
    vote => 'Sign vote',
    selfUpgrade => 'Upgrade shielded keys',
    shielding => 'Shield funds',
    migration || saplingToIronwood => 'Move to Ironwood',
    saplingConsolidation => 'Move Sapling funds',
  };

  bool get isSaplingMove =>
      this == saplingToIronwood || this == saplingConsolidation;

  static SpecialRequestKind? fromRound(NativeSigningRoundReview? round) {
    if (round == null) return null;
    if (round.voting != null) return vote;
    if (round.shielded?.selfUpgrade == true) return selfUpgrade;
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
                label: 'Voting key from Vizor Wallet',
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
          const Note(ScreenCopy.noFundsSent, tone: NoteTone.ok),
          sectionGap,
          Section(
            footer: ScreenCopy.snapshotFromWallet,
            children: [
              DetailRow(
                label: 'Account',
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
                const DetailRow(
                  label: 'Network',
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
    final upgrade = round.shielded;
    final notes = shielding
        ? null
        : upgrade?.fundedNotes ??
              round.members.single.review.review.inputs
                  .where(
                    (input) =>
                        input.authorization == SpendInputAuthorization.required,
                  )
                  .length;
    final caption = switch (notes) {
      null => null,
      1 => '1 note in one transaction',
      _ => '$notes notes in one transaction',
    };
    final amount = upgrade?.returnedZat ?? round.presentation.headlineZat;
    final spends = [
      if (upgrade == null)
        for (final member in round.members) member.review.review,
    ];
    final compact = upgrade != null || reviewProvesOwnedDestinations(spends);
    final stays = DetailRow(
      label: 'Stays in',
      crossAxisAlignment: WrapCrossAlignment.center,
      valueContent: VaultIdentityValue(
        inheritNameStyle: true,
        fallbackName: walletName,
      ),
    );
    final exposure = upgrade == null
        ? reviewExposure(spends, round: round)
        : upgrade.orchardReleasedZat > 0
        ? ScreenCopy.orchardReleaseDisclosure(
            round.network.amount(upgrade.orchardReleasedZat),
          )
        : null;
    final facts = <Widget>[
      ReviewFactWithWarning(
        fact: DetailRow(
          label: 'Moves',
          mergeSemantics: false,
          spacing: 8,
          verticalPadding: ReviewPoolFlow.rowPadding(spends),
          crossAxisAlignment: WrapCrossAlignment.center,
          valueContent: upgrade == null
              ? ReviewPoolFlow(reviews: spends)
              : ReviewPoolFlow.shielded(upgrade),
        ),
        warning: upgrade == null && round.changeIndexUnusual
            ? const ChangeIndexUnusualWarning()
            : null,
      ),
      if (compact) stays,
      if (round.network == SpendNetwork.testnet)
        const DetailRow(
          label: ScreenCopy.networkLabel,
          value: ScreenCopy.zcashTestnet,
        ),
      ...reviewMoveMemoRows(spends),
      ReviewFactWithWarning(
        fact: DetailRow(
          label: 'Tx fee',
          value: round.network.amount(round.feeZat),
        ),
        warning: NetworkFeeWarning.forRound(round),
      ),
      if (!compact) stays,
      if (reviewExpiryWarning(spends) case final expiry?)
        DetailRow(label: ScreenCopy.expiry, value: expiry),
      VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.reviewTotalDebit,
        child: DetailRow(
          label: 'Total leaving',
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
            'From $walletName',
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
        if (upgrade != null) ...[
          const Note(
            'Only the network fee leaves this vault',
            tone: NoteTone.ok,
          ),
          const SizedBox(height: 16),
        ] else if (connectionWarning == null)
          SizedBox(
            height: kind == SpecialRequestKind.saplingToIronwood ? 8 : 24,
          ),
        if (exposure != null) ...[
          Note(exposure, tone: NoteTone.warn),
          const SizedBox(height: 16),
        ],
      ],
      keyRows: [Section(children: facts)],
      details: upgrade == null
          ? ReviewDetailsEntry.transaction(onPressed: openDetails)
          : ReviewDetailsEntry(
              child: DetailsLink(
                label: ScreenCopy.transactionDetails,
                subtitle: 'Vault is offline and can’t check your full balance.',
                identifier: VaultSemanticIds.reviewTransactionDetails,
                onPressed: openDetails,
              ),
            ),
    );
  }
}
