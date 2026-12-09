import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultCautionCard;
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../wallet/widgets/passphrase_wallet_badge.dart';
import 'review_route.dart';

class _ExperimentalChip extends StatelessWidget {
  const _ExperimentalChip();

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: const Align(
      child: KindChip(
        label: '${ScreenCopy.zcashTestnet} · Experimental',
        icon: VaultIcons.experimental,
        tone: ChipTone.warn,
      ),
    ),
  );
}

/// An experimental post-quantum payment, from immutable native facts.
///
/// Every output has its own address here, unlike an ordinary payment's change:
/// this review cannot prove which post-quantum outputs are ours, so it hides none.
class PqTransparentReview extends StatelessWidget {
  const PqTransparentReview({
    super.key,
    required this.review,
    required this.walletName,
    this.isPassphraseWallet = false,
    this.connectionWarning,
  });

  final NativePqTransparentContent review;
  final String walletName;
  final bool isPassphraseWallet;
  final Widget? connectionWarning;

  /// Only a move between balances has kinds of address of ours to tell apart.
  String _kind(NativePqTransparentOutput output) => !output.isOurs
      ? ScreenCopy.transparentAddress
      : output.isShielded
      ? ScreenCopy.thisAccountShielded
      : !output.isQuantumSafe
      ? ScreenCopy.thisAccountTransparent
      : review.isMoveIn || review.isMoveOut
      ? ScreenCopy.thisAccountQuantumSafe
      : ScreenCopy.thisAccount;

  /// Says that an output is verified as ours only where that tells it from a claim.
  String _amountLabel(NativePqTransparentOutput output) => !output.isOurs
      ? ScreenCopy.toRecipient
      : review.isMoveOut && !output.isQuantumSafe
      ? ScreenCopy.verifiedThisAccount
      : ScreenCopy.backToYou;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _ExperimentalChip(),
      VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.reviewSource,
        child: ReviewActionAmount(
          action: review.isShielding
              ? ScreenCopy.youShield
              : review.isMove
              ? ScreenCopy.youMove
              : ScreenCopy.youSend,
          amountZat: review.amountZat,
          centered: true,
        ),
      ),
      if (isPassphraseWallet) const Align(child: PassphraseWalletBadge()),
      ?connectionWarning,
      if (connectionWarning == null) const SizedBox(height: 24),
      VaultCautionCard(
        text:
            ScreenCopy.recipientPrivacyCaution(
              review.payments.length,
              movesSaplingToIronwood: false,
            ) ??
            ScreenCopy.retainedPublicInputPrivacy,
      ),
      sectionGap,
      for (final (index, output) in review.outputs.indexed) ...[
        VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.reviewOutputSummary(index),
          child: PayeeCard(
            kind: _kind(output),
            address: output.address,
            transparent: !output.isShielded,
            addressIdentifier: VaultSemanticIds.reviewOutputAddress(index),
            amount: DetailRow(
              label: _amountLabel(output),
              value: formatZat(output.amountZat),
            ),
          ),
        ),
        sectionGap,
      ],
      Section(
        children: [
          const KindRow(
            ScreenCopy.pqTransparentSigningSetting,
            caveat: 'Experimental',
          ),
          if (review.isMoveIn)
            const DetailRow(
              label: ScreenCopy.from,
              value: ScreenCopy.transparent,
            ),
          DetailRow(label: ScreenCopy.signingWith, value: walletName),
          const DetailRow(
            label: ScreenCopy.networkLabel,
            value: ScreenCopy.zcashTestnet,
          ),
          DetailRow(label: 'Tx fee', value: formatZat(review.feeZat)),
          if (review.feeAboveStandard) const NetworkFeeWarning(),
          DetailRow(
            label: 'Expires at block',
            value: formatBlockHeight(review.expiryHeight),
          ),
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewTotalDebit,
            child: DetailRow(
              label: 'Total leaving',
              value: formatZat(review.totalLeavingZat),
              emphasis: true,
            ),
          ),
        ],
      ),
      if (review.changeIndexUnusual) const ChangeIndexUnusualWarning(),
    ],
  );
}

/// A request for post-quantum public keys, from immutable native facts. It spends
/// nothing, so it has no amount, recipient or fee.
class PqKeysReview extends StatelessWidget {
  const PqKeysReview({
    super.key,
    required this.review,
    required this.walletName,
    this.isPassphraseWallet = false,
    this.connectionWarning,
  });

  final NativePqKeysContent review;
  final String walletName;
  final bool isPassphraseWallet;
  final Widget? connectionWarning;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _ExperimentalChip(),
      if (isPassphraseWallet) ...[
        const SizedBox(height: 12),
        const Align(child: PassphraseWalletBadge()),
      ],
      ?connectionWarning,
      if (connectionWarning == null) const SizedBox(height: 24),
      Section(
        children: [
          DetailRow(
            label: ScreenCopy.sharingLabel,
            value: ScreenCopy.publicKeyCount(review.keyCount),
          ),
          DetailRow(label: ScreenCopy.walletLabel, value: walletName),
          const DetailRow(
            label: ScreenCopy.networkLabel,
            value: ScreenCopy.zcashTestnet,
          ),
        ],
      ),
      sectionGap,
      const Note(ScreenCopy.noFundsSent, tone: NoteTone.ok),
      const SizedBox(height: 12),
      const VaultCautionCard(text: ScreenCopy.publicKeysAccess),
    ],
  );
}
