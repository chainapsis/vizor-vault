import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import 'review_presentation.dart';
import 'review_route.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultCautionCard;
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

enum SpecialRequestKind {
  vote,
  shielding,
  migration,
  saplingToIronwood,
  saplingConsolidation;

  String get title => switch (this) {
    vote => 'Sign vote',
    shielding => 'Shield funds',
    migration || saplingToIronwood => 'Move to Ironwood',
    saplingConsolidation => 'Move Sapling funds',
  };

  bool get isSaplingMove =>
      this == saplingToIronwood || this == saplingConsolidation;

  static SpecialRequestKind? fromRound(NativeSigningRoundReview? round) {
    if (round == null) return null;
    if (round.voting != null) return vote;
    if (round.roundCount == 1 &&
        round.members.length == 1 &&
        round.allMembersShielding) {
      return shielding;
    }
    if (round.roundCount != 1 || round.members.length != 1) return null;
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
  });

  final SpecialRequestKind kind;
  final NativeSigningRoundReview round;
  final String walletName;
  final VoidCallback openDetails;

  @override
  Widget build(BuildContext context) {
    final vote = round.voting;
    final unit = round.network == SpendNetwork.testnet ? 'TAZ' : 'ZEC';
    if (vote != null) {
      final eyebrow = round.roundCount > 1
          ? 'Voting power · Round ${round.roundIndex + 1} of ${round.roundCount}'
          : ScreenCopy.votingPower;
      final from = 'From $walletName';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: const ValueKey('review-action-amount'),
            label:
                '${ScreenCopy.votingPower} ${formatReviewZecAmount(vote.delegatedAmountZat)} $unit',
            excludeSemantics: true,
            child: AmountHero(
              chip: const KindChip(label: 'Voting', icon: VaultIcons.vote),
              eyebrow: eyebrow,
              amount: formatReviewZecAmount(vote.delegatedAmountZat),
              unit: unit,
            ),
          ),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: from),
                if (round.network == SpendNetwork.testnet)
                  const TextSpan(text: ' · ${ScreenCopy.zcashTestnet}'),
              ],
            ),
            key: const ValueKey('intent-from-alias'),
            textAlign: TextAlign.center,
            style: context.type.callout.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
          sectionGap,
          Section(
            children: [
              DetailRow(
                label: 'Voting key from Vizor',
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
            footer: 'Round name and snapshot are from Vizor.',
            children: [
              DetailRow(
                label: ScreenCopy.votingRoundLabel,
                value: vote.roundName,
              ),
              DetailRow(
                label: ScreenCopy.snapshotHeight,
                value: '${vote.snapshotHeight}',
              ),
            ],
          ),
          sectionGap,
          DetailsLink(
            label: ScreenCopy.delegationDetails,
            identifier: VaultSemanticIds.reviewDelegationDetails,
            onPressed: openDetails,
          ),
        ],
      );
    }

    final shielding = kind == SpecialRequestKind.shielding;
    final fromPool = switch (kind) {
      SpecialRequestKind.shielding => ScreenCopy.transparent,
      SpecialRequestKind.migration => ScreenCopy.orchard,
      _ => ScreenCopy.sapling,
    };
    final toPool = switch (kind) {
      SpecialRequestKind.shielding => ScreenCopy.addressResultShielded,
      SpecialRequestKind.saplingConsolidation => ScreenCopy.sapling,
      _ => ScreenCopy.ironwood,
    };
    final notes = shielding
        ? null
        : round.members.single.review.review.inputs
              .where(
                (input) =>
                    input.authorization == SpendInputAuthorization.required,
              )
              .length;
    final amount = shielding
        ? round.shieldedValueIncreaseZat
        : round.internalOutputZat;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.reviewSource,
          child: Semantics(
            key: const ValueKey('review-action-amount'),
            excludeSemantics: true,
            label: [
              '${shielding ? ScreenCopy.youShield : ScreenCopy.youMove} ${formatReviewZecAmount(amount)} $unit',
              'From $walletName',
              if (round.network == SpendNetwork.testnet)
                ' · ${ScreenCopy.zcashTestnet}',
            ].join('\n'),
            child: AmountHero(
              amount: formatReviewZecAmount(amount),
              unit: unit,
              chip: KindChip(
                label: shielding ? 'Shielding' : 'Migration',
                icon: shielding ? VaultIcons.shield : VaultIcons.layers,
              ),
              caption: notes == null
                  ? null
                  : notes == 1
                  ? '1 note in one transaction'
                  : '$notes notes in one transaction',
            ),
          ),
        ),
        sectionGap,
        if (kind == SpecialRequestKind.saplingToIronwood) ...[
          const VaultCautionCard(text: ScreenCopy.saplingToIronwoodPrivacy),
          sectionGap,
        ],
        Section(
          children: [
            DetailRow(
              label: 'Moves',
              valueContent: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                children: [
                  Text(fromPool),
                  Semantics(
                    key: const ValueKey('review-pool-direction'),
                    label: ScreenCopy.to,
                    child: Icon(
                      VaultIcons.arrowForward,
                      color: context.colors.inkTertiary,
                      size: 20,
                    ),
                  ),
                  Text(toPool),
                ],
              ),
            ),
            DetailRow(label: 'Tx fee', value: formatZat(round.feeZat)),
            if (round.feeAboveStandard) const NetworkFeeWarning(),
            DetailRow(label: 'Stays in', value: walletName),
            if (round.members.any(
              (member) => member.review.review.expiryHeight == 0,
            ))
              const DetailRow(
                label: ScreenCopy.expiry,
                value: ScreenCopy.noExpiry,
              ),
            VaultIdentifiedSemantics(
              identifier: VaultSemanticIds.reviewTotalDebit,
              child: DetailRow(
                label: 'Total leaving',
                value: formatZat(round.totalLeavingZat),
                emphasis: true,
              ),
            ),
          ],
        ),
        if (round.changeIndexUnusual) const ChangeIndexUnusualWarning(),
        sectionGap,
        DetailsLink(
          label: ScreenCopy.transactionDetails,
          subtitle: ScreenCopy.transactionDetailsContents,
          identifier: VaultSemanticIds.reviewTransactionDetails,
          onPressed: openDetails,
        ),
      ],
    );
  }
}
