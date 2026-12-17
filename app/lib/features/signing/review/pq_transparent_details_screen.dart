import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart' show formatBlockHeight;
import '../../../core/review/spend_review.dart' show SpendNetwork;
import '../../../core/design/widgets/note.dart';
import 'tex_payment_route.dart';
import 'pq_output_kind.dart';
import 'review_details_components.dart' show ReviewSigningAccountValue;

/// Transaction details of a post-quantum payment, from the same immutable native
/// facts as its review.
class PqTransparentDetailsScreen extends StatelessWidget {
  const PqTransparentDetailsScreen({
    super.key,
    required this.review,
    required this.walletName,
    required this.onBack,
    this.isPassphraseWallet = false,
  });

  final NativePqTransparentContent review;
  final String walletName;
  final bool isPassphraseWallet;
  final VoidCallback onBack;

  String _label(NativePqTransparentOutput output) => switch (output.role) {
    PqOutputRole.intermediate => ScreenCopy.temporaryAddress,
    PqOutputRole.recipient => ScreenCopy.toRecipient,
    PqOutputRole.ownAddressPayment => ScreenCopy.paymentToOwnAddress,
    PqOutputRole.verifiedReturn => ScreenCopy.backToYou,
  };

  @override
  Widget build(BuildContext context) {
    final outputs = review.linkedTex
        ? review.outputs.where((o) => o.role == PqOutputRole.ownAddressPayment)
        : review.outputs;
    final page = StepScaffold(
      title: ScreenCopy.transactionDetails,
      onBack: onBack,
      content: [
        Section(
          children: [
            DetailRow(
              label: ScreenCopy.signingWith,
              valueContent: ReviewSigningAccountValue(
                accountLabel: walletName,
                isPassphraseWallet: isPassphraseWallet,
              ),
            ),
            DetailRow(
              label: ScreenCopy.networkLabel,
              value: review.network == SpendNetwork.testnet
                  ? ScreenCopy.zcashTestnet
                  : ScreenCopy.zcashMainnet,
            ),
          ],
        ),
        sectionGap,
        if (review.linkedTex) ...[TexPaymentRoute.bonsai(review), sectionGap],
        Section(
          label: ScreenCopy.inputs,
          children: [
            DetailRow(
              label: review.linkedTex
                  ? ScreenCopy.quantumSafeFunds
                  : review.inputKind == PqInputKind.transparent
                  ? 'Inputs · ${ScreenCopy.transparent}'
                  : 'Inputs · ${ScreenCopy.quantumSafeFunds}',
              value: review.network.amount(review.inputZat),
            ),
          ],
        ),
        sectionGap,
        if (outputs.isNotEmpty || !review.linkedTex) ...[
          Section(
            label: ScreenCopy.outputs,
            children: [
              for (final output in outputs)
                DetailRow(
                  label: _label(output),
                  value: review.network.amount(output.amountZat),
                  below: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        pqOutputKindLabel(output.kind),
                        style: context.type.callout,
                      ),
                      const SizedBox(height: 4),
                      AddressBlock(output.address),
                    ],
                  ),
                ),
              if (!review.linkedTex)
                DetailRow(
                  label: 'Fee',
                  value: review.network.amount(review.feeZat),
                ),
            ],
          ),
          sectionGap,
        ],
        if (review.linkedTex) ...[
          const Note(ScreenCopy.quantumSafeFundsPaymentNote),
          sectionGap,
        ],
        Section(
          label: ScreenCopy.expiry,
          children: [
            DetailRow(
              label: 'Expires at block',
              value: formatBlockHeight(review.expiryHeight),
            ),
          ],
        ),
      ],
      actions: [
        VaultButton.secondary(label: 'Back to review', onPressed: onBack),
      ],
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Allow for the title bar, Back dock and one visible fact.
      minimum: VaultTaskMinimum.withContent(context, 54),
      child: page,
    );
  }
}
