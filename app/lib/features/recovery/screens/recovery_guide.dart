import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/vault_button.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/vault_circular_button.dart';

import '../../../app/app_controller.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/action_dock.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_window_layout.dart';

/// Guidance does not retrieve keys, erase storage, replace a vault or reconnect
/// the device. Ordinary device faults and possible word exposure stay distinct.
class RecoveryGuide extends StatelessWidget {
  const RecoveryGuide({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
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
    final support =
        controller.guideFromStorage && controller.guideProblem != null
        ? VaultProblemDetails.content(controller.guideProblem!)
        : null;
    final page = Semantics(
      identifier: VaultSemanticIds.screenRecovery,
      container: true,
      child: Scaffold(
        appBar: vaultAppBar(
          context,
          leadingWidth: 68,
          leadingPadding: const EdgeInsets.symmetric(horizontal: 10),
          leading: VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.actionBack,
            child: IconButton(
              onPressed: controller.closeRecoveryGuide,
              padding: EdgeInsets.zero,
              icon: const VaultCircularButton(
                child: VaultIcon.headerBack(semanticLabel: ScreenCopy.back),
              ),
            ),
          ),
          title: const Text(ScreenCopy.recovery),
        ),
        body: SafeArea(
          child: VaultPage(
            horizontalInset: 16,
            verticalInset: 0,
            child: ScrollAffordance(
              builder: (scroll) => ListView(
                controller: scroll,
                padding: EdgeInsets.only(
                  top: 20,
                  bottom: controller.guideFromStorage
                      ? VaultSpacing.lg
                      : VaultSpacing.md,
                ),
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
                              ? ScreenCopy.restoredWordsRemainExposed
                              : ScreenCopy.keepUntilRestoredVerified,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(color: context.secondaryText),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: VaultSpacing.md),
                  VaultSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: VaultSpacing.md,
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
                  const SizedBox(height: VaultSpacing.md),
                  const Note.caution(ScreenCopy.keepRecoveryWordsOffline),
                  const SizedBox(height: VaultSpacing.md),
                  VaultSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: VaultSpacing.md,
                    ),
                    child: Column(
                      children: [
                        VaultDetailsRow(
                          label: ScreenCopy.fullRecoverySteps,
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
                        VaultListRow(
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
                      style: Theme.of(context).textTheme.bodyLarge
                          ?.copyWith(color: context.secondaryText),
                    ),
                    const SizedBox(height: 4),
                    VaultSurface(
                      padding: const EdgeInsets.symmetric(
                        horizontal: VaultSpacing.md,
                      ),
                      child: VaultListRow(
                        label: ScreenCopy.removeWalletFromPhone,
                        destructive: true,
                        semanticsIdentifier: VaultSemanticIds.retirementEntry,
                        onTap: controller.openRetirement,
                      ),
                    ),
                  ],
                  if (!controller.guideFromStorage)
                    if (controller.guideProblem case final problem?)
                      VaultProblemDetails(problem: problem),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: controller.guideFromStorage
            ? VaultActionDock(
                child: VaultSupportActions(
                  details: support,
                  actions: [
                    VaultButton(
                      label: ScreenCopy.backToWalletCheck,
                      onPressed: controller.closeRecoveryGuide,
                      identifier: VaultSemanticIds.setupBackToCheck,
                    ),
                  ],
                ),
              )
            : null,
      ),
    );
    return VaultTaskFrame(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      // Reserve the header, storage actions when present and one step.
      minimum: VaultTaskMinimum.withContent(
        context,
        54,
        fixedHeight:
            VaultTaskMinimum.bar +
            (controller.guideFromStorage ? VaultTaskMinimum.dock : 0) +
            (support == null ? 0 : 64),
      ),
      child: page,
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
          padding: const EdgeInsets.symmetric(vertical: VaultSpacing.sm),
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
              const SizedBox(width: VaultSpacing.sm),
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
