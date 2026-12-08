import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/task_components.dart'
    show VaultInlineDetails;
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/spend_review.dart';
import 'review_route.dart';
import 'review_details_components.dart' show ReviewSigningAccountValue;
import 'owned_move_presentation.dart';

/// Read-only groups over the same immutable round and bound detail callback.
class RoundDetailsScreen extends StatelessWidget {
  const RoundDetailsScreen({
    super.key,
    required this.round,
    required this.walletName,
    required this.technicalDetails,
    required this.onBack,
    this.fromBatchSummary = false,
    this.isPassphraseWallet = false,
  });

  final NativeSigningRoundReview round;
  final String walletName;
  final Widget technicalDetails;
  final VoidCallback onBack;
  final bool fromBatchSummary, isPassphraseWallet;

  @override
  Widget build(BuildContext context) {
    final vote = round.voting;
    final paymentMembers = round.isPayment
        ? round.members
        : const <NativeSigningRoundMember>[];
    final spends = paymentMembers.map((member) => member.review.review);
    final owned = vote == null && reviewProvesOwnedDestinations(spends);
    Iterable<SpendOutput> destinations(NativeSigningRoundMember member) {
      final spend = member.review.review;
      if (owned) {
        return spend.outputs.where(
          (output) =>
              output.amountZat > 0 &&
              !round.isIntermediateOutput(member.globalOrdinal, output),
        );
      }
      final payments = spend.paymentDestinations
          .where(
            (output) =>
                !round.isIntermediateOutput(member.globalOrdinal, output),
          )
          .toList();
      return payments.isNotEmpty
          ? payments
          : spend.internalOutputs.where(
              (output) =>
                  !round.isIntermediateOutput(member.globalOrdinal, output),
            );
    }

    final publicRecipients = [
      for (final member in paymentMembers)
        for (final output in destinations(member))
          if (output.pool == SpendPool.transparent) output,
    ].length;
    final publicSource = spends.any(
      (spend) =>
          spend.transparentInputs.isNotEmpty ||
          spend.internalOutputs.any(
            (output) => output.pool == SpendPool.transparent,
          ),
    );
    final crossPool = spends.any(
      (spend) =>
          spend.poolBalances.where((pool) => pool.netZat != 0).length > 1,
    );
    final privacy = ScreenCopy.recipientPrivacyCaution(
      publicRecipients,
      movesSaplingToIronwood: spends.any(
        (spend) => spend.movesSaplingToIronwood,
      ),
    );
    return StepScaffold(
      title: vote == null
          ? ScreenCopy.transactionDetails
          : ScreenCopy.delegationDetails,
      onBack: onBack,
      content: [
        Section(
          children: [
            if (owned) const KindRow(ScreenCopy.move),
            DetailRow(
              label: ScreenCopy.signingWith,
              valueContent: ReviewSigningAccountValue(
                accountLabel: walletName,
                isPassphraseWallet: isPassphraseWallet,
              ),
            ),
            DetailRow(
              label: ScreenCopy.networkLabel,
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
              const KindRow('Voting'),
              DetailRow(
                label: ScreenCopy.votingPower,
                value: formatZat(vote.delegatedAmountZat),
              ),
              DetailRow(
                label: ScreenCopy.amountBeforeRounding,
                value: formatZat(vote.rawAmountZat),
              ),
              if (vote.members.length > 1)
                for (final (index, member) in vote.members.indexed)
                  DetailRow(
                    label: ScreenCopy.qrPart(index + 1, vote.members.length),
                    value: formatZat(member.delegatedAmountZat),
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
          const Note(ScreenCopy.snapshotFromWallet),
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
          if (!owned && (privacy != null || publicSource || crossPool)) ...[
            Note(
              privacy ??
                  (publicSource
                      ? ScreenCopy.publicInputPrivacy
                      : ScreenCopy.crossPoolPrivacy),
              tone: NoteTone.warn,
            ),
            sectionGap,
          ],
          if (!owned)
            Section(
              children: [
                if (round.externalOutgoingZat > 0)
                  DetailRow(
                    label: ScreenCopy.toRecipients,
                    value: formatZat(round.externalOutgoingZat),
                  ),
                DetailRow(label: 'Total fees', value: formatZat(round.feeZat)),
                if (round.feeAboveStandard) const NetworkFeeWarning(),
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
          if (!owned && round.changeIndexUnusual)
            const ChangeIndexUnusualWarning(),
          if (!owned) sectionGap,
          for (final (index, member) in round.members.indexed) ...[
            Section(
              label: ScreenCopy.transactionOf(index + 1, round.members.length),
              footer: !owned || index == round.members.length - 1
                  ? ScreenCopy.offlineChainLimit
                  : null,
              children: [
                for (final output in destinations(member))
                  DetailRow(
                    label: output.role != SpendOutputRole.externalPayment
                        ? ScreenCopy.verifiedThisAccount
                        : output.pool == SpendPool.transparent
                        ? ScreenCopy.transparentAddress
                        : ScreenCopy.shieldedAddress,
                    value: formatZat(output.amountZat),
                    below: AddressBlock(output.address),
                  ),
                DetailRow(
                  label: 'Tx fee',
                  value: formatZat(member.review.review.feeZat),
                ),
                if (member.review.review.feeAboveStandard)
                  const NetworkFeeWarning(),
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
            if (member.changeIndexUnusual) const ChangeIndexUnusualWarning(),
            sectionGap,
          ],
          if (owned && round.intermediates.isNotEmpty) ...[
            Section(
              label: 'Spent from an earlier transaction',
              children: [
                for (final (index, link) in round.intermediates.indexed)
                  DetailRow(
                    label:
                        '${ScreenCopy.outputOrdinal(index + 1)} · ${switch (link.pool) {
                          SpendPool.transparent => ScreenCopy.transparent,
                          SpendPool.sapling => ScreenCopy.sapling,
                          SpendPool.orchard => ScreenCopy.orchard,
                          SpendPool.ironwood => ScreenCopy.ironwood,
                        }}',
                    value: formatZat(link.valueZat),
                  ),
              ],
            ),
            sectionGap,
          ],
        ],
        if (!owned) sectionGap,
        VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.reviewSupportDetails,
          child: VaultDisclosureRow(
            label: ScreenCopy.detailsForSupport,
            children: [
              VaultSheetScope(
                child: VaultInlineDetails(child: technicalDetails),
              ),
            ],
          ),
        ),
      ],
      actions: [
        VaultButton.secondary(
          label: fromBatchSummary ? 'Back to summary' : 'Back to review',
          onPressed: onBack,
        ),
      ],
    );
  }
}
