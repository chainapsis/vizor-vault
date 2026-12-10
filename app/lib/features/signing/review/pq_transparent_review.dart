import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultCautionCard;
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../wallet/widgets/passphrase_wallet_badge.dart';
import 'review_layout.dart';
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

/// The amount, the vault and network, and one plain line on what is public.
class _QuantumStorageHeadline extends StatelessWidget {
  const _QuantumStorageHeadline({
    required this.action,
    required this.amountZat,
    required this.walletName,
    required this.note,
    required this.isPassphraseWallet,
  });

  final String action, walletName, note;
  final int amountZat;
  final bool isPassphraseWallet;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return VaultIdentifiedSemantics(
      identifier: VaultSemanticIds.reviewSource,
      child: Column(
        children: [
          ReviewActionAmount(
            action: action,
            amountZat: amountZat,
            centered: true,
          ),
          Text(
            '$walletName · ${ScreenCopy.zcashTestnet}',
            textAlign: TextAlign.center,
            style: small,
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              note,
              textAlign: TextAlign.center,
              style: small?.copyWith(color: context.secondaryText),
            ),
          ),
          if (isPassphraseWallet) ...[
            const SizedBox(height: 12),
            const PassphraseWalletBadge(),
          ],
        ],
      ),
    );
  }
}

/// A post-quantum payment, move in or withdrawal, from immutable native facts.
///
/// Every output keeps its own address here, unlike an ordinary payment's
/// change: before signing proves them, the outputs claimed as ours are claims.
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

  /// The outputs the headline amount counts.
  bool _headline(NativePqTransparentOutput output) => review.isMove
      ? output.isOurs && output.isQuantumSafe != review.isMoveOut
      : !output.isOurs;

  String _kind(NativePqTransparentOutput output) => output.isQuantumSafe
      ? ScreenCopy.quantumStorage
      : !output.isOurs
      ? ScreenCopy.transparentAddress
      : output.isShielded
      ? ScreenCopy.shieldedYours
      : ScreenCopy.transparentYours;

  /// A move that leaves nothing outside Quantum storage reads as a move-in.
  String get _note => !review.isMove
      ? ScreenCopy.quantumStoragePaymentNote
      : review.isShielding
      ? ScreenCopy.quantumStorageShieldNote
      : review.isMoveOut
      ? ScreenCopy.quantumStorageMoveOutNote
      : ScreenCopy.quantumStorageMoveInNote;

  @override
  Widget build(BuildContext context) {
    final headline = review.outputs.where(_headline).toList();
    final ordered = [
      ...headline,
      ...review.outputs.where((output) => !_headline(output)),
    ];
    return SigningReviewLayout(
      value: _QuantumStorageHeadline(
        action: review.isShielding
            ? ScreenCopy.youShield
            : review.isMove
            ? ScreenCopy.youMove
            : ScreenCopy.youSend,
        amountZat: review.amountZat,
        walletName: walletName,
        note: _note,
        isPassphraseWallet: isPassphraseWallet,
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null) const SizedBox(height: 24),
      ],
      keyRows: [
        for (final output in ordered) ...[
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewOutputSummary(
              review.outputs.indexOf(output),
            ),
            child: PayeeCard(
              kind: _kind(output),
              address: output.address,
              transparent: !output.isShielded,
              quantumSafe: output.isQuantumSafe,
              addressIdentifier: VaultSemanticIds.reviewOutputAddress(
                review.outputs.indexOf(output),
              ),
              amount: headline.length == 1 && identical(headline.single, output)
                  ? null
                  : DetailRow(
                      label: !output.isOurs
                          ? ScreenCopy.toRecipient
                          : output.isQuantumSafe
                          ? ScreenCopy.backToQuantumStorage
                          : ScreenCopy.backToYou,
                      value: formatZat(output.amountZat),
                    ),
            ),
          ),
          sectionGap,
        ],
        Section(
          children: [
            ReviewFactWithWarning(
              fact: DetailRow(label: 'Tx fee', value: formatZat(review.feeZat)),
              warning: review.feeAboveStandard
                  ? const NetworkFeeWarning()
                  : null,
            ),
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
        if (review.outputs.any((output) => output.isQuantumSafe)) ...[
          sectionGap,
          const Note(ScreenCopy.quantumStorageCheckedAtSigning),
        ],
      ],
    );
  }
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
