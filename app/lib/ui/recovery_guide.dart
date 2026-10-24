import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';
import 'task_components.dart';
import 'action_dock.dart';
import 'vault_problem.dart';
import 'vault_problem_details.dart';
import 'unlock_help_screen.dart';

/// Guidance does not retrieve keys, erase storage, replace a vault or reconnect
/// the device. Ordinary device faults and possible word exposure stay distinct.
class RecoveryGuide extends StatelessWidget {
  const RecoveryGuide({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    if (controller.recoveryTopic == RecoveryTopic.unlockHelp) {
      return UnlockHelpScreen(controller: controller);
    }
    final exposure = controller.recoveryTopic == RecoveryTopic.phraseExposure;
    final steps = exposure
        ? const [
            (
              'Create a fresh wallet',
              'Use different recovery words on another prepared offline signer.',
            ),
            (
              'Connect and verify the new account',
              'Use the new signer’s account QR to connect it to your wallet app, then verify its receiving address on that signer before sending funds.',
            ),
            (
              'Move funds with your wallet app',
              'If protected access still works, use your existing signer to authorize the move. Otherwise, restore the old wallet on another prepared offline signer first. Keep access to the old wallet until your wallet app confirms the move to the fresh wallet.',
            ),
            (
              'Retire the old signer last',
              'Confirm the transfer in your wallet app before removing old custody. This guide does not erase a vault.',
            ),
          ]
        : const [
            (
              'Keep your recovery backup',
              'Keep this phone and your backup. Do not overwrite its storage or reinstall the app as a repair.',
            ),
            (
              'Restore on another offline phone',
              'Prepare another offline phone, then enter your existing recovery words directly in its native recovery screen.',
            ),
            (
              'Verify before using it',
              'Check that the restored account and receiving address match your existing account. Retire the old signer only after verifying recovery.',
            ),
          ];
    return Scaffold(
      appBar: hazeAppBar(
        context,
        leading: IconButton(
          tooltip: 'Back',
          onPressed: controller.closeRecoveryGuide,
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('Recovery'),
      ),
      body: SafeArea(
        child: HazePage(
          child: ScrollAffordance(
            builder: (scroll) => ListView(
              controller: scroll,
              children: [
                if (controller.guideProblem case final problem?) ...[
                  Text(problem.title),
                  if (problem.kind == VaultProblemKind.cleanupUncertain)
                    const Text(
                      'Close and reopen this app before another protected action.',
                    ),
                  const SizedBox(height: 12),
                ],
                Text(
                  exposure
                      ? 'Protect a fresh wallet'
                      : 'Recover on another offline phone',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  exposure
                      ? 'Restoring the same recovery words does not make them secret again.'
                      : 'Keep this phone and your backup until the restored account is verified.',
                ),
                const SizedBox(height: 16),
                for (final (index, step) in steps.indexed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '${index + 1}. ${step.$1}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                const SizedBox(height: 12),
                const HazeNotice(
                  tone: HazeNoticeTone.caution,
                  title: 'Keep recovery words off connected devices',
                ),
                const SizedBox(height: 12),
                HazeDetailsRow(
                  label: 'Details',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final step in steps) ...[
                        Text(
                          step.$1,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(step.$2),
                        const SizedBox(height: 16),
                      ],
                      const Text(
                        'Enter recovery words only on a prepared offline signer. Never send them through QR or type them into your wallet app. A device fault does not by itself prove that recovery words were exposed.',
                      ),
                    ],
                  ),
                ),
                HazeSettingsRow(
                  label: exposure
                      ? 'Review a phone or wallet data problem'
                      : 'Recovery words may be exposed',
                  onTap: controller.canOpenRecoveryGuide
                      ? () => controller.openRecoveryGuide(
                          topic: exposure
                              ? RecoveryTopic.deviceFault
                              : RecoveryTopic.phraseExposure,
                        )
                      : null,
                ),
                if (controller.canOpenRetirement) ...[
                  const SizedBox(height: 24),
                  Text(
                    'Danger',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  HazeSurface(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: HazeSettingsRow(
                      label: 'Remove wallet from this phone',
                      destructive: true,
                      onTap: controller.openRetirement,
                    ),
                  ),
                ],
                if (controller.guideProblem case final problem?)
                  VaultProblemDetails(problem: problem),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        child: HazeButton(
          label: controller.guideFromStorage ? 'Back to wallet check' : 'Back',
          onPressed: controller.closeRecoveryGuide,
        ),
      ),
    );
  }
}
