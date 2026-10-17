import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';
import 'task_heading.dart';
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
              'Restore on another signer',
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
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: HazeSizing.contentWidth,
            ),
            child: LayoutBuilder(
              builder: (context, bounds) => ScrollAffordance(
                key: ValueKey(controller.recoveryTopic),
                builder: (scroll) => ListView(
                  controller: scroll,
                  padding: EdgeInsets.fromLTRB(
                    HazeSpacing.pageInset(bounds.maxWidth),
                    24,
                    HazeSpacing.pageInset(bounds.maxWidth),
                    28,
                  ),
                  children: [
                    if (controller.guideProblem case final problem?) ...[
                      Text(
                        problem.title,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(problem.description),
                      const SizedBox(height: 28),
                    ],
                    TaskHeading(
                      icon: exposure
                          ? Icons.warning_amber_outlined
                          : Icons.restore_outlined,
                      title: exposure
                          ? 'Protect a fresh wallet'
                          : 'Recover on another signer',
                      description: exposure
                          ? 'Restoring the same recovery words does not make them secret again.'
                          : 'A device or storage fault does not by itself prove that your recovery words were exposed.',
                    ),
                    const SizedBox(height: 32),
                    for (final (index, step) in steps.indexed) ...[
                      Semantics(
                        header: true,
                        child: Text(
                          '${index + 1}. ${step.$1}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        step.$2,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 28),
                    ],
                    const HazeNotice(
                      tone: HazeNoticeTone.caution,
                      icon: Icons.key_outlined,
                      title: 'Recovery words stay offline',
                      body: 'Enter recovery words only in the signer’s native recovery screen. Never send them through QR or type them into another app.',
                    ),
                    const SizedBox(height: 24),
                    TextButton(
                      onPressed: controller.canOpenRecoveryGuide
                          ? () => controller.openRecoveryGuide(
                              topic: exposure
                                  ? RecoveryTopic.deviceFault
                                  : RecoveryTopic.phraseExposure,
                            )
                          : null,
                      child: Text(
                        exposure
                            ? 'This is a device or storage fault'
                            : 'My recovery words may be exposed',
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: controller.closeRecoveryGuide,
                      child: Text(
                        controller.guideFromStorage
                            ? 'Back to storage status'
                            : 'Back to security',
                      ),
                    ),
                    if (controller.canOpenRetirement) ...[
                      const SizedBox(height: 16),
                      TextButton(
                        onPressed: controller.openRetirement,
                        child: const Text('Remove wallet from this phone'),
                      ),
                    ],
                    if (controller.guideProblem case final problem?)
                      VaultProblemDetails(problem: problem),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
