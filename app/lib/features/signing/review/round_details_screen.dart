import 'review_exposure.dart';
import 'tex_payment_route.dart';
import '../../../core/design/widgets/review_currency.dart';
import '../../../core/design/theme/theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/spend_review.dart';
import 'review_details_components.dart' show ReviewSigningAccountValue;
import 'owned_move_presentation.dart';
import 'review_pool_flow.dart';
import 'review_decision_facts.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Read-only groups over the same immutable round and bound detail callback.
class RoundDetailsScreen extends StatelessWidget {
  const RoundDetailsScreen({
    super.key,
    required this.round,
    required this.walletName,
    required this.onBack,
    this.fromBatchSummary = false,
    this.isPassphraseWallet = false,
  });

  final NativeSigningRoundReview round;
  final String walletName;
  final VoidCallback onBack;
  final bool fromBatchSummary, isPassphraseWallet;

  @override
  Widget build(BuildContext context) {
    final vote = round.voting;
    final paymentMembers = round.isPayment
        ? round.members
        : const <NativeSigningRoundMember>[];
    final spends = paymentMembers.map((member) => member.review.review);
    final compact = vote == null && reviewProvesOwnedDestinations(spends);
    final ownedDestinations =
        vote == null && decodedDestinationsAreOwned(spends);
    final route = TexPaymentRoute.forRound(round);
    final page = StepScaffold(
      title: vote == null
          ? ScreenCopy.transactionDetails
          : ScreenCopy.delegationDetails,
      onBack: onBack,
      content: [
        Section(
          children: [
            DetailRow(
              label: ScreenCopy.signingWith,
              textStyle: context.type.callout,
              crossAxisAlignment: WrapCrossAlignment.center,
              valueContent: ReviewSigningAccountValue(
                accountLabel: walletName,
                isPassphraseWallet: isPassphraseWallet,
              ),
            ),
            DetailRow(
              label: ScreenCopy.networkLabel,
              textStyle: context.type.callout,
              value: round.network == SpendNetwork.testnet
                  ? ScreenCopy.zcashTestnet
                  : ScreenCopy.zcashMainnet,
            ),
          ],
        ),
        sectionGap,
        if (vote != null) ...[
          Section(
            children: [
              DetailRow(
                label: ScreenCopy.votingPower,
                value: round.network.amount(vote.delegatedAmountZat),
              ),
              DetailRow(
                label: ScreenCopy.amountBeforeRounding,
                value: round.network.amount(vote.rawAmountZat),
              ),
              if (vote.members.length > 1)
                for (final (index, member) in vote.members.indexed)
                  DetailRow(
                    label: ScreenCopy.qrPart(index + 1, vote.members.length),
                    value: round.network.amount(member.delegatedAmountZat),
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
          Note(ScreenCopy.snapshotFromWallet),
          sectionGap,
          Section(
            label: ScreenCopy.delegationRecipient,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: AddressBlock(
                  vote.hotkeyAddress,
                  semanticsLabel: ScreenCopy.delegationRecipientSemantics(
                    vote.hotkeyAddress,
                  ),
                ),
              ),
            ],
          ),
        ] else ...[
          if (route != null) ...[route, sectionGap],
          Section(
            label: l10n.pools,
            footer: route == null
                ? null
                : l10n.transferFundsPayment(
                    round.intermediates.single.actionIndex + 1,
                  ),
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: ReviewPoolFlow(reviews: spends.toList(), round: round),
                ),
              ),
            ],
          ),
          sectionGap,
          if (reviewExposure(spends, round: round) case final message?) ...[
            Note(message, tone: NoteTone.warn),
            sectionGap,
          ],
          if (route != null)
            ..._transferDetails(round.members.first.review.review)
          else ...[
            if (!compact)
              Section(
                children: [
                  if (round.externalOutgoingZat > 0)
                    DetailRow(
                      label: ScreenCopy.toRecipients,
                      value: round.network.amount(round.externalOutgoingZat),
                    ),
                  DetailRow(
                    label: l10n.totalFees,
                    value: round.network.amount(round.feeZat),
                  ),
                  VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.reviewTotalDebit,
                    child: DetailRow(
                      label: l10n.totalLeaving,
                      value: round.network.amount(round.totalLeavingZat),
                      emphasis: true,
                    ),
                  ),
                ],
              ),
            if (!compact) sectionGap,
            for (final (index, member) in round.members.indexed) ...[
              Section(
                label: ScreenCopy.transactionOf(
                  index + 1,
                  round.members.length,
                ),
                footer: !compact || index == round.members.length - 1
                    ? '${ScreenCopy.offlineChainLimit}${(compact ? spends.any((spend) => spend.scope is DependentSpendScope) : member.review.review.scope is DependentSpendScope) ? '${vaultLanguage.sentenceGap}${ScreenCopy.scheduleDetail}' : ''}'
                    : null,
                children: [
                  ...reviewOutputRows(
                    member.review.review,
                    move:
                        ownedDestinations ||
                        (fromBatchSummary &&
                            member.review.review.paymentDestinations.isEmpty &&
                            decodedDestinationsAreOwned([
                              member.review.review,
                            ])),
                    isIntermediate: (output) =>
                        round.isIntermediateOutput(member.ordinal, output),
                  ),
                  DetailRow(
                    label: l10n.txFee,
                    value: round.network.amount(member.review.review.feeZat),
                  ),
                  ...reviewNonstandardInputRows(member.review.review),
                  ...reviewScheduleRows(member.review.review),
                  DetailRow(
                    label: ScreenCopy.expiryLabel(
                      member.review.review.expiryHeight,
                    ),
                    value: member.review.review.expiryHeight == 0
                        ? ScreenCopy.noExpiry
                        : formatBlockHeight(member.review.review.expiryHeight),
                  ),
                ],
              ),
              sectionGap,
            ],
            if (round.intermediates.isNotEmpty) ...[
              Section(
                label: l10n.spentFromAnEarlierTransaction,
                children: [
                  for (final link in round.intermediates)
                    DetailRow(
                      label:
                          '${ScreenCopy.fromTransaction(link.parentOrdinal + 1)} · ${reviewPoolName(link.pool)}',
                      value: round.network.amount(link.valueZat),
                      below: Text(
                        ScreenCopy.outputOrdinal(link.actionIndex + 1),
                      ),
                    ),
                ],
              ),
              sectionGap,
            ],
          ],
        ],
      ],
      actions: [
        VaultButton.secondary(
          label: fromBatchSummary ? l10n.backToSummary : l10n.backToReview,
          onPressed: onBack,
        ),
      ],
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Reserve the title bar, Back dock and a visible row of details.
      minimum: VaultTaskMinimum.withContent(context, 54),
      child: page,
    );
  }

  List<Widget> _transferDetails(SpendReview transfer) {
    final inputs = reviewNonstandardInputRows(transfer);
    final outputs = reviewOutputRows(
      transfer,
      move: false,
      shownInRoute: (output) => round.isIntermediateOutput(0, output),
    );
    return [
      if (inputs.isNotEmpty) ...[
        Section(label: ScreenCopy.inputs, children: inputs),
        sectionGap,
      ],
      if (outputs.isNotEmpty) ...[
        Section(label: ScreenCopy.outputs, children: outputs),
        sectionGap,
      ],
      Section(
        label: ScreenCopy.expiry,
        footer: ScreenCopy.offlineChainLimit,
        children: [
          DetailRow(
            label: ScreenCopy.expiryLabel(transfer.expiryHeight),
            value: transfer.expiryHeight == 0
                ? ScreenCopy.noExpiry
                : formatBlockHeight(transfer.expiryHeight),
          ),
        ],
      ),
    ];
  }
}
