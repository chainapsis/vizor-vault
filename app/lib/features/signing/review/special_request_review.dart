import '../../../core/design/widgets/vault_identity.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import 'review_presentation.dart';
import 'review_route.dart';
import 'review_layout.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/review/review_memo.dart';
import 'review_pool_flow.dart';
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
    final spend = round.members.single.review.review;
    final publicSource =
        spend.transparentInputs.isNotEmpty ||
        spend.internalOutputs.any((o) => o.pool == SpendPool.transparent);
    final crossPool = spend.poolBalances.where((p) => p.netZat != 0).length > 1;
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
      1 => '1 note in one transaction',
      _ => '$notes notes in one transaction',
    };
    final amount = shielding
        ? round.shieldedValueIncreaseZat
        : round.internalOutputZat;
    final compact = reviewProvesOwnedDestinations(
      round.members.map((member) => member.review.review),
    );
    final facts = <Widget>[
      ReviewFactWithWarning(
        fact: DetailRow(
          label: 'Moves',
          mergeSemantics: false,
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          valueContent: ReviewPoolFlow(
            reviews: round.members
                .map((member) => member.review.review)
                .toList(),
          ),
        ),
        warning: round.changeIndexUnusual
            ? const ChangeIndexUnusualWarning()
            : null,
      ),
      if (compact) ...[
        DetailRow(
          label: 'Stays in',
          crossAxisAlignment: WrapCrossAlignment.center,
          valueContent: VaultIdentityValue(
            inheritNameStyle: true,
            fallbackName: walletName,
          ),
        ),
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
        ReviewFactWithWarning(
          fact: DetailRow(label: 'Tx fee', value: formatZat(round.feeZat)),
          warning: round.feeAboveStandard ? const NetworkFeeWarning() : null,
        ),
      ] else ...[
        ReviewFactWithWarning(
          fact: DetailRow(label: 'Tx fee', value: formatZat(round.feeZat)),
          warning: round.feeAboveStandard ? const NetworkFeeWarning() : null,
        ),
        DetailRow(
          label: 'Stays in',
          crossAxisAlignment: WrapCrossAlignment.center,
          valueContent: VaultIdentityValue(
            inheritNameStyle: true,
            fallbackName: walletName,
          ),
        ),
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
        if (connectionWarning == null)
          SizedBox(
            height: kind == SpecialRequestKind.saplingToIronwood ? 8 : 24,
          ),
        if (publicSource) ...[
          Note(
            shielding
                ? ScreenCopy.shieldingPublicSourceDetail
                : ScreenCopy.retainedPublicInputPrivacy,
            tone: NoteTone.warn,
          ),
          const SizedBox(height: 16),
        ],
        if (!shielding && crossPool) ...[
          const Note(ScreenCopy.retainedCrossPoolPrivacy, tone: NoteTone.warn),
          const SizedBox(height: 16),
        ],
        if (kind == SpecialRequestKind.saplingToIronwood) ...[
          const Note(ScreenCopy.saplingToIronwoodPrivacy, tone: NoteTone.warn),
          const SizedBox(height: 16),
        ],
      ],
      keyRows: [Section(children: facts)],
      details: ReviewDetailsEntry(
        child: DetailsLink(
          label: ScreenCopy.transactionDetails,
          identifier: VaultSemanticIds.reviewTransactionDetails,
          subtitle: ScreenCopy.transactionDetailsContents,
          onPressed: openDetails,
        ),
      ),
    );
  }
}
