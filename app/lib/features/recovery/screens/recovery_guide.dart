import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/step_scaffold.dart' show BackChevron;
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/action_dock.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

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
    return Semantics(
      identifier: VaultSemanticIds.screenRecovery,
      container: true,
      child: Scaffold(
        appBar: vaultAppBar(
          context,
          leading: BackChevron(onPressed: controller.closeRecoveryGuide),
          title: const Text(ScreenCopy.recovery),
        ),
        body: SafeArea(
          child: VaultPage(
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
                        BalancedText(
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
                  GroupCard(
                    dividerIndent: 60,
                    children: [
                      for (final (index, step) in steps.indexed)
                        _RecoveryStep(number: index + 1, title: step.$1),
                    ],
                  ),
                  const SizedBox(height: VaultSpacing.md),
                  const VaultCautionCard(
                    text: ScreenCopy.keepRecoveryWordsOffline,
                  ),
                  const SizedBox(height: VaultSpacing.md),
                  GroupCard(
                    dividerIndent: 16,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: VaultDetailsRow(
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
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: VaultListRow(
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
                      ),
                    ],
                  ),
                  if (controller.canOpenRetirement) ...[
                    const SizedBox(height: 24),
                    Text(
                      ScreenCopy.danger,
                      style: Theme.of(context).textTheme.bodyLarge
                          ?.copyWith(color: context.secondaryText),
                    ),
                    const SizedBox(height: 4),
                    GroupCard(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: VaultListRow(
                            label: ScreenCopy.removeWalletFromPhone,
                            destructive: true,
                            semanticsIdentifier:
                                VaultSemanticIds.retirementEntry,
                            onTap: controller.openRetirement,
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (controller.guideProblem case final problem?)
                    VaultProblemDetails(problem: problem),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: controller.guideFromStorage
            ? VaultActionDock(
                child: VaultButton(
                  label: ScreenCopy.backToWalletCheck,
                  onPressed: controller.closeRecoveryGuide,
                  semanticsIdentifier: VaultSemanticIds.setupBackToCheck,
                ),
              )
            : null,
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
    final colors = context.colors;
    final type = context.type;
    return Semantics(
      container: true,
      label: ScreenCopy.numberedStep(number, title),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: colors.surfaceSunken,
                shape: BoxShape.circle,
              ),
              child: Text(
                '$number',
                style: type.headline.copyWith(color: colors.ink, fontSize: 16),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: BalancedText(
                title,
                style: type.headline.copyWith(color: colors.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
