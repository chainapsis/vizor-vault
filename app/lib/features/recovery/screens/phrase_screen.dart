import 'package:material_ui/material_ui.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../../../app/app_controller.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/copy/app_messages.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/reveal_consent.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/vault_icon.dart';

class PhraseScreen extends StatelessWidget {
  const PhraseScreen({
    super.key,
    required this.controller,
    required this.accountName,
  });
  final AppController controller;
  final AccountDisplayName accountName;

  @override
  Widget build(BuildContext context) => RevealConsent(
    title: ScreenCopy.recoveryWords,
    heading: ScreenCopy.recoveryWords,
    presentation: RevealConsentPresentation.recoveryWords,
    warning: ScreenCopy.recoveryWordsConsent,
    scopeLabels: [
      accountName.signingLabel,
      signerNetworkState.signerNetworkLabel,
      ScreenCopy.recoveryBackup,
    ],
    cautionLabels: {
      if (kSignerNetwork == 'testnet') signerNetworkState.signerNetworkLabel,
    },
    binding: 'phrase-reveal',
    label: ScreenCopy.slideToViewWords,
    compactLabel: ScreenCopy.viewWords,
    cancelLabel: ScreenCopy.closePhraseViewing,
    enabled: !controller.busy && controller.canViewRecoveryWords,
    onApproved: () async {
      controller.acknowledgePhrase(true);
      await controller.launchPhraseView();
    },
    onCancel: controller.closePhraseView,
    details: const Text(ScreenCopy.phraseViewingDetails),
    body: controller.storageProblem.primaryPhraseCode == null
        ? null
        : VaultStatusPanel(
            centerContent: true,
            icon: VaultGlyph.keyOff,
            title: ScreenCopy.viewingStopped,
            message:
                (controller.phraseMessage == null
                    ? null
                    : AppCopy.message(controller.phraseMessage!)) ??
                ScreenCopy.retryWhileAppActive,
            primary: const SizedBox.shrink(),
            supportDetails: VaultProblemDetails.content(
              controller.storageProblem,
            ),
          ),
    status: controller.phraseMessage != null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(AppCopy.message(controller.phraseMessage!)),
              ),
              if (controller.phraseMessage ==
                  AppMessage.phraseScreenshotExposure)
                TextButton(
                  onPressed: controller.busy
                      ? null
                      : controller.reviewRecoveryWordExposure,
                  child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
                ),
            ],
          )
        : controller.phraseBusy
        ? const Text(ScreenCopy.finishPhraseViewing)
        : null,
    supportDetails: VaultProblemDetails(problem: controller.storageProblem),
    screenSemanticsIdentifier: VaultSemanticIds.screenPhrase,
    approvalSemanticsIdentifier: VaultSemanticIds.phraseApprove,
    cancelSemanticsIdentifier: VaultSemanticIds.phraseClose,
    detailsSemanticsIdentifier: VaultSemanticIds.reviewDetails,
  );
}
