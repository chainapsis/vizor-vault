import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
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
            verticalInset: HazeSpacing.lg,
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
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          exposure
                              ? ScreenCopy.protectFreshWallet
                              : ScreenCopy.recoverOnOfflinePhone,
                          style: Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(fontSize: 26, height: 30 / 26),
                        ),
                        const SizedBox(height: HazeSpacing.xs),
                        Text(
                          exposure
                              ? ScreenCopy.restoredWordsRemainExposed
                              : ScreenCopy.keepUntilRestoredVerified,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: context.secondaryText),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.md),
                  HazeSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HazeSpacing.md,
                    ),
                    child: Column(
                      children: [
                        for (final (index, step) in steps.indexed) ...[
                          if (index > 0) const Divider(height: 1),
                          _RecoveryStep(number: index + 1, title: step.$1),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: HazeSpacing.md),
                  const HazeNotice(
                    tone: HazeNoticeTone.caution,
                    title: ScreenCopy.keepRecoveryWordsOffline,
                  ),
                  const SizedBox(height: HazeSpacing.md),
                  HazeSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: HazeSpacing.md,
                    ),
                    child: Column(
                      children: [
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
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                                const SizedBox(height: 8),
                                Text(step.$2),
                                const SizedBox(height: 16),
                              ],
                              const Text(ScreenCopy.recoveryGuideDetail),
                            ],
                          ),
                        ),
                        const Divider(height: 1),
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
                      ],
                    ),
                  ),
                  if (controller.canOpenRetirement) ...[
                    const SizedBox(height: 24),
                    Text(
                      ScreenCopy.danger,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(height: 4),
                    HazeSurface(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HazeSpacing.md,
                      ),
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

class _RecoveryStep extends StatelessWidget {
  const _RecoveryStep({required this.number, required this.title});

  final int number;
  final String title;

  @override
  Widget build(BuildContext context) {
    final badgeSize = MediaQuery.textScalerOf(context).scale(26);
    return Semantics(
      container: true,
      label: ScreenCopy.numberedStep(number, title),
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: HazeSpacing.sm),
          child: Row(
            children: [
              Container(
                width: badgeSize,
                height: badgeSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: Theme.of(context).dividerColor),
                ),
                child: Text(
                  '$number',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontSize: 13,
                    height: 1,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: HazeSpacing.sm),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
