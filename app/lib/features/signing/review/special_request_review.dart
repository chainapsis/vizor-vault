import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/pool_badge.dart';
import 'review_presentation.dart';
import 'review_route.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/review/review_memo.dart';
import '../../wallet/widgets/passphrase_wallet_badge.dart';
import 'owned_move_presentation.dart';
import 'signing_intent_review.dart' show ReviewMessageRow;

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
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: const ValueKey('review-action-amount'),
            label:
                '${ScreenCopy.votingPower} ${formatReviewZecAmount(vote.delegatedAmountZat)} $unit',
            excludeSemantics: true,
            child: AmountHero(
              amount: formatReviewZecAmount(vote.delegatedAmountZat),
              unit: unit,
            ),
          ),
          ?connectionWarning,
          if (connectionWarning == null) const SizedBox(height: 24),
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
            footer: 'Round name and snapshot are from Vizor Wallet.',
            children: [
              DetailRow(
                label: 'Account',
                value: walletName,
                valueLeading: accountAvatar,
              ),
              const KindRow('Voting'),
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
    final compact = reviewProvesOwnedDestinations(
      round.members.map((member) => member.review.review),
    );
    final facts = <Widget>[
      if (!compact) KindRow(shielding ? 'Shielding' : 'Migration'),
      DetailRow(
        label: 'Moves',
        valueContent: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            _MovementPoolTag(fromPool, transparent: shielding),
            Semantics(
              key: const ValueKey('review-pool-direction'),
              label: ScreenCopy.to,
              child: Icon(
                VaultIcons.arrowForward,
                color: context.colors.inkTertiary,
                size: 20,
              ),
            ),
            _MovementPoolTag(toPool),
          ],
        ),
      ),
      if (compact) ...[
        DetailRow(label: 'Stays in', value: walletName),
        if (round.network == SpendNetwork.testnet)
          const DetailRow(
            label: ScreenCopy.networkLabel,
            value: ScreenCopy.zcashTestnet,
          ),
        for (final member in round.members)
          for (final output in member.review.review.outputs)
            if (output.memo case final memo?
                when memo.kind != ReviewMemoKind.empty)
              if (memo.kind == ReviewMemoKind.arbitrary ||
                  (memo.decodedText?.isNotEmpty ?? false))
                ReviewMessageRow(
                  value: memo.kind == ReviewMemoKind.arbitrary
                      ? ScreenCopy.memoDataDetails
                      : memo.decodedText!,
                ),
        Column(
          children: [
            DetailRow(label: 'Tx fee', value: formatZat(round.feeZat)),
            if (round.feeAboveStandard)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: NetworkFeeWarning(),
              ),
          ],
        ),
      ] else ...[
        DetailRow(label: 'Tx fee', value: formatZat(round.feeZat)),
        if (round.feeAboveStandard) const NetworkFeeWarning(),
        DetailRow(label: 'Stays in', value: walletName),
      ],
      if (round.members.any((member) => member.review.review.expiryHeight == 0))
        DetailRow(label: ScreenCopy.expiry, value: ScreenCopy.noExpiry),
      VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.reviewTotalDebit,
        child: DetailRow(
          label: 'Total leaving',
          value: formatZat(round.totalLeavingZat),
          emphasis: true,
        ),
      ),
    ];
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
              caption: notes == null
                  ? null
                  : notes == 1
                  ? '1 note in one transaction'
                  : '$notes notes in one transaction',
            ),
          ),
        ),
        ?connectionWarning,
        if (isPassphraseWallet) const Align(child: PassphraseWalletBadge()),
        if (connectionWarning == null)
          SizedBox(
            height: kind == SpecialRequestKind.saplingToIronwood ? 8 : 24,
          ),
        if (kind == SpecialRequestKind.saplingToIronwood) ...[
          const Note(ScreenCopy.saplingToIronwoodPrivacy, tone: NoteTone.warn),
          const SizedBox(height: 16),
        ],
        Section(children: facts),
        if (round.changeIndexUnusual) const ChangeIndexUnusualWarning(),
        SizedBox(
          height: compact
              ? 8
              : kind == SpecialRequestKind.saplingToIronwood
              ? 16
              : 24,
        ),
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

class _MovementPoolTag extends StatelessWidget {
  const _MovementPoolTag(this.label, {this.transparent = false});
  final String label;
  final bool transparent;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: transparent
          ? context.colors.warnSoft
          : context.colors.surfaceSunken,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: PoolBadge(shielded: !transparent, label: label),
    ),
  );
}
