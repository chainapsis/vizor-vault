import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../wallet/widgets/passphrase_wallet_badge.dart';
import 'review_layout.dart';
import 'review_route.dart';

/// The amount. The vault and network are in Transaction details.
class _QuantumStorageHeadline extends StatelessWidget {
  const _QuantumStorageHeadline({
    required this.action,
    required this.amountZat,
    required this.isPassphraseWallet,
  });

  final String action;
  final int amountZat;
  final bool isPassphraseWallet;

  @override
  Widget build(BuildContext context) => VaultIdentifiedSemantics(
    identifier: VaultSemanticIds.reviewSource,
    child: Column(
      children: [
        ReviewActionAmount(
          action: action,
          amountZat: amountZat,
          centered: true,
        ),
        if (isPassphraseWallet) const PassphraseWalletBadge(),
      ],
    ),
  );
}

/// A post-quantum payment, move in or withdrawal, from immutable native facts.
///
/// Every output keeps its own address here, unlike an ordinary payment's
/// change: before signing proves them, the outputs claimed as ours are claims.
class PqTransparentReview extends StatelessWidget {
  const PqTransparentReview({
    super.key,
    required this.review,
    this.isPassphraseWallet = false,
    this.connectionWarning,
    this.onOpenDetails,
  });

  final NativePqTransparentContent review;
  final bool isPassphraseWallet;
  final Widget? connectionWarning;

  /// Opens Transaction details, which names the vault and the network.
  final VoidCallback? onOpenDetails;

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
        isPassphraseWallet: isPassphraseWallet,
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null) const SizedBox(height: 24),
        Note(_note),
        sectionGap,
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
        // Signing proves only the Quantum storage outputs claimed as this
        // vault's; an external Quantum storage recipient is not checked.
        if (review.outputs.any(
          (output) => output.isQuantumSafe && output.isOurs,
        )) ...[
          sectionGap,
          Note(
            review.isMove
                ? ScreenCopy.quantumStorageCheckedAtSigning
                : ScreenCopy.quantumStorageChangeCheckedAtSigning,
          ),
        ],
      ],
      details: onOpenDetails == null
          ? null
          : ReviewDetailsEntry(
              child: DetailsLink(
                label: ScreenCopy.transactionDetails,
                identifier: VaultSemanticIds.reviewTransactionDetails,
                onPressed: onOpenDetails!,
              ),
            ),
    );
  }
}
