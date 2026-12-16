import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import 'review_layout.dart';
import 'review_route.dart';

/// The amount. The vault and network are in Transaction details.
class _QuantumStorageHeadline extends StatelessWidget {
  const _QuantumStorageHeadline({
    required this.action,
    required this.amountZat,
  });

  final String action;
  final int amountZat;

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

  String _kind(NativePqTransparentOutput output) =>
      output.role == PqOutputRole.ownAddressPayment
      ? ScreenCopy.paymentToOwnAddress
      : switch (output.kind) {
          NativePqTransparentOutputKind.quantumSafe =>
            ScreenCopy.quantumStorage,
          NativePqTransparentOutputKind.transparent =>
            ScreenCopy.transparentAddress,
          NativePqTransparentOutputKind.shielded => ScreenCopy.shieldedYours,
          NativePqTransparentOutputKind.transparentChange =>
            ScreenCopy.transparentYours,
        };

  String get _note => switch (review.action) {
    PqReviewAction.send => ScreenCopy.quantumStoragePaymentNote,
    PqReviewAction.shielding => ScreenCopy.quantumStorageShieldNote,
    PqReviewAction.moveOut => ScreenCopy.quantumStorageMoveOutNote,
    PqReviewAction.moveIn => ScreenCopy.quantumStorageMoveInNote,
  };

  @override
  Widget build(BuildContext context) {
    final headline = review.outputs.where((output) => output.headline).toList();
    final ordered = [
      ...headline,
      ...review.outputs.where((output) => !output.headline),
    ];
    return SigningReviewLayout(
      value: _QuantumStorageHeadline(
        action: switch (review.action) {
          PqReviewAction.send => ScreenCopy.youSend,
          PqReviewAction.shielding => ScreenCopy.youShield,
          PqReviewAction.moveIn || PqReviewAction.moveOut => ScreenCopy.youMove,
        },
        amountZat: review.headlineZat,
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
                      label: switch (output.role) {
                        PqOutputRole.recipient => ScreenCopy.toRecipient,
                        PqOutputRole.ownAddressPayment =>
                          ScreenCopy.toOwnAddress,
                        PqOutputRole.verifiedReturn => ScreenCopy.backToYou,
                      },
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
          (output) => output.role == PqOutputRole.ownAddressPayment,
        )) ...[
          sectionGap,
          const Note(ScreenCopy.quantumStorageOwnPaymentCheckedAtSigning),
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
