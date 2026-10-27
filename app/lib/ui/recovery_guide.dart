import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'scroll_affordance.dart';
import 'haze_components.dart';
import 'task_components.dart';
import 'action_dock.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'vault_problem.dart';
import 'vault_problem_details.dart';
import 'unlock_help_screen.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';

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
            (ScreenCopy.freshWalletStep, ScreenCopy.freshWalletStepDetail),
            (
              ScreenCopy.connectFreshAccountStep,
              ScreenCopy.connectFreshAccountStepDetail,
            ),
            (ScreenCopy.moveFundsStep, ScreenCopy.moveFundsStepDetail),
            (
              ScreenCopy.retireOldSignerStep,
              ScreenCopy.retireOldSignerStepDetail,
            ),
          ]
        : const [
            (
              ScreenCopy.keepRecoveryBackupStep,
              ScreenCopy.keepRecoveryBackupStepDetail,
            ),
            (
              ScreenCopy.restoreOfflineStep,
              ScreenCopy.restoreOfflineStepDetail,
            ),
            (
              ScreenCopy.verifyRecoveryStep,
              ScreenCopy.verifyRecoveryStepDetail,
            ),
          ];
    return Semantics(
      identifier: VaultSemanticIds.screenRecovery,
      container: true,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          leading: VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.actionBack,
            child: IconButton(
              tooltip: ScreenCopy.back,
              onPressed: controller.closeRecoveryGuide,
              icon: const Icon(Icons.arrow_back),
            ),
          ),
          title: const Text(ScreenCopy.recovery),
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
                      const Text(ScreenCopy.reopenBeforeProtectedAction),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    exposure
                        ? ScreenCopy.protectFreshWallet
                        : ScreenCopy.recoverOnOfflinePhone,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    exposure
                        ? ScreenCopy.restoredWordsRemainExposed
                        : ScreenCopy.keepUntilRestoredVerified,
                  ),
                  const SizedBox(height: 16),
                  for (final (index, step) in steps.indexed)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        ScreenCopy.numberedStep(index + 1, step.$1),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  const SizedBox(height: 12),
                  const HazeNotice(
                    tone: HazeNoticeTone.caution,
                    title: ScreenCopy.keepRecoveryWordsOffline,
                  ),
                  const SizedBox(height: 12),
                  HazeDetailsRow(
                    label: ScreenCopy.details,
                    semanticsIdentifier: VaultSemanticIds.recoveryDetails,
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
                        const Text(ScreenCopy.recoveryGuideDetail),
                      ],
                    ),
                  ),
                  HazeSettingsRow(
                    label: exposure
                        ? ScreenCopy.reviewPhoneProblem
                        : ScreenCopy.recoveryWordsMayBeExposed,
                    onTap: controller.canOpenRecoveryGuide
                        ? () => controller.openRecoveryGuide(
                            topic: exposure
                                ? RecoveryTopic.deviceFault
                                : RecoveryTopic.phraseExposure,
                          )
                        : null,
                    semanticsIdentifier: exposure
                        ? VaultSemanticIds.recoverySteps
                        : VaultSemanticIds.recoveryExposure,
                  ),
                  if (controller.canOpenRetirement) ...[
                    const SizedBox(height: 24),
                    Text(
                      ScreenCopy.danger,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(height: 4),
                    HazeSurface(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: HazeSettingsRow(
                        label: ScreenCopy.removeWalletFromPhone,
                        destructive: true,
                        semanticsIdentifier: VaultSemanticIds.retirementEntry,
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
            label: controller.guideFromStorage
                ? ScreenCopy.backToWalletCheck
                : ScreenCopy.back,
            onPressed: controller.closeRecoveryGuide,
            semanticsIdentifier: controller.guideFromStorage
                ? VaultSemanticIds.setupBackToCheck
                : VaultSemanticIds.actionPageBack,
          ),
        ),
      ),
    );
  }
}
