import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart'
    show formatZat, formatBlockHeight;
import 'review_details_components.dart' show ReviewSigningAccountValue;

/// Transaction details of a post-quantum payment, from the same immutable native
/// facts as its review. Bonsai is Testnet only.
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

  /// A move-in puts coins into Quantum storage; nothing comes back to it.
  String _label(NativePqTransparentOutput output) => !output.isOurs
      ? ScreenCopy.toRecipient
      : output.isQuantumSafe
      ? review.isMoveIn
            ? 'To ${ScreenCopy.quantumStorage}'
            : ScreenCopy.backToQuantumStorage
      : ScreenCopy.backToYou;

  @override
  Widget build(BuildContext context) {
    final inputZat =
        review.outputs.fold(0, (sum, output) => sum + output.amountZat) +
        review.feeZat;
    return StepScaffold(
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
            const DetailRow(
              label: ScreenCopy.networkLabel,
              value: ScreenCopy.zcashTestnet,
            ),
          ],
        ),
        sectionGap,
        Section(
          label: ScreenCopy.inputs,
          children: [
            DetailRow(
              label: review.isMoveIn
                  ? 'Inputs · ${ScreenCopy.transparent}'
                  : 'Inputs · ${ScreenCopy.quantumStorage}',
              value: formatZat(inputZat),
            ),
          ],
        ),
        sectionGap,
        Section(
          label: ScreenCopy.outputs,
          children: [
            for (final output in review.outputs)
              DetailRow(
                label: _label(output),
                value: formatZat(output.amountZat),
              ),
            DetailRow(label: 'Fee', value: formatZat(review.feeZat)),
          ],
        ),
        sectionGap,
        Section(
          label: ScreenCopy.expiry,
          footer: "Vizor Vault can't see the current block height.",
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
  }
}
