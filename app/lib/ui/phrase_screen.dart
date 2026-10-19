import 'package:flutter/material.dart';

import '../data/signer_network.dart';
import '../data/vault_service.dart';
import 'app_controller.dart';
import 'reveal_consent.dart';
import 'task_components.dart';
import 'vault_problem_details.dart';

class PhraseScreen extends StatelessWidget {
  const PhraseScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => RevealConsent(
    title: 'Recovery words',
    heading: 'View in private',
    description: 'Your recovery words give full access to your funds. View them only where no one can see your screen.',
    warning: 'Never share these words or record your screen.',
    scopeLabels: [
      'Account 0',
      controller.inventory?.state == VaultState.networkMismatch
          ? 'Different network'
          : kSignerNetworkLabel,
      'Recovery backup',
    ],
    cautionLabels: {
      if (controller.inventory?.state == VaultState.networkMismatch)
        'Different network'
      else if (kSignerNetwork == 'testnet')
        kSignerNetworkLabel,
    },
    binding: 'phrase-reveal',
    label: 'Slide to view words',
    cancelLabel: 'Close phrase viewing',
    enabled: !controller.busy && controller.canViewRecoveryWords,
    onApproved: () async {
      controller.acknowledgePhrase(true);
      await controller.launchPhraseView();
    },
    onCancel: controller.closePhraseView,
    details: const Text(
      'Enter recovery words only in the offline signer’s recovery screen. Never enter them in your wallet app or send them through a QR. Screen capture protection depends on your operating system; keep cameras and other people away. A passphrase wallet also needs its exact passphrase; these recovery words do not include it.',
    ),
    body: controller.storageProblem.primaryPhraseCode == null
        ? null
        : HazeStatusPanel(
            centerContent: true,
            icon: Icons.key_off_outlined,
            title: 'Viewing stopped',
            message:
                controller.phraseMessage ??
                'Try again while this app is active.',
            primary: const SizedBox.shrink(),
            secondary: const HazeDetailsRow(
              label: 'Details',
              child: Text(
                'View only in a private place. Never share recovery words or record your screen. A passphrase wallet also needs its exact passphrase.',
              ),
            ),
            supportDetails: VaultProblemDetails.content(
              controller.storageProblem,
            ),
          ),
    status: controller.phraseMessage != null
        ? Semantics(liveRegion: true, child: Text(controller.phraseMessage!))
        : controller.phraseBusy
        ? const Text('Finish viewing on this phone before continuing.')
        : null,
    supportDetails: VaultProblemDetails(problem: controller.storageProblem),
  );
}
