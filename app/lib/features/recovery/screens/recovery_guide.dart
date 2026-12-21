import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/vault_button.dart';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/review_parts.dart' show DetailsLink;
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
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
      child: StepScaffold(
        navigationTitle: ScreenCopy.recovery,
        onBack: controller.closeRecoveryGuide,
        handlesSystemBack: false,
        title:
            controller.guideProblem?.title ??
            (exposure
                ? ScreenCopy.recoveryWordsMayBeExposed
                : ScreenCopy.reviewPhoneProblem),
        subtitle: exposure
            ? ScreenCopy.restoredWordsRemainExposed
            : ScreenCopy.keepUntilRestoredVerified,
        content: [
          if (controller.guideProblem?.kind ==
              VaultProblemKind.cleanupUncertain)
            const Note.caution(ScreenCopy.reopenBeforeProtectedAction),
          GroupCard(
            children: [
              for (final (index, step) in steps.indexed)
                _RecoveryStep(number: index + 1, title: step.$1),
            ],
          ),
          const SizedBox(height: VaultSpace.md),
          const Note.caution(ScreenCopy.keepRecoveryWordsOffline),
          const SizedBox(height: VaultSpace.md),
          DetailsLink(
            label: ScreenCopy.fullRecoverySteps,
            identifier: VaultSemanticIds.recoveryDetails,
            onPressed: () => showVaultDetailsSheet<void>(
              context,
              title: ScreenCopy.fullRecoverySteps,
              child: Builder(
                builder: (context) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final step in steps) ...[
                      Text(
                        step.$1,
                        style: context.type.headline.copyWith(
                          color: context.colors.ink,
                        ),
                      ),
                      const SizedBox(height: VaultSpace.xs),
                      Text(
                        step.$2,
                        style: context.type.body.copyWith(
                          color: context.colors.inkSecondary,
                        ),
                      ),
                      const SizedBox(height: VaultSpace.md),
                    ],
                    Text(
                      ScreenCopy.recoveryGuideDetail,
                      style: context.type.body.copyWith(
                        color: context.colors.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (support != null) VaultSupportDetails(details: support),
          const SizedBox(height: VaultSpace.md),
          GroupCard(
            children: [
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
          if (controller.canOpenRetirement) ...[
            const SizedBox(height: VaultSpace.md),
            const SectionLabel(ScreenCopy.danger),
            GroupCard(
              children: [
                VaultListRow(
                  label: ScreenCopy.removeWalletFromPhone,
                  destructive: true,
                  semanticsIdentifier: VaultSemanticIds.retirementEntry,
                  onTap: controller.openRetirement,
                ),
              ],
            ),
          ],
          if (!controller.guideFromStorage)
            if (controller.guideProblem case final problem?)
              VaultProblemDetails(problem: problem),
        ],
        actions: [
          if (controller.guideFromStorage)
            VaultButton(
              label: ScreenCopy.backToWalletCheck,
              onPressed: controller.closeRecoveryGuide,
              identifier: VaultSemanticIds.setupBackToCheck,
            ),
        ],
      ),
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Reserve the header, storage actions when present and one step.
      minimum: VaultTaskMinimum.withContent(
        context,
        54,
        fixedHeight:
            VaultTaskMinimum.bar +
            (controller.guideFromStorage ? VaultTaskMinimum.dock : 0),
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
    final badgeSize = MediaQuery.textScalerOf(context)
        .scale(26)
        .clamp(26.0, 36.0);
    return Semantics(
      container: true,
      label: ScreenCopy.numberedStep(number, title),
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: VaultSpace.md,
            vertical: VaultSpace.sm,
          ),
          child: Row(
            children: [
              Container(
                width: badgeSize,
                height: badgeSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.colors.canvas,
                  shape: BoxShape.circle,
                  border: Border.all(color: context.colors.hairline),
                ),
                child: FittedBox(
                  child: Text(
                    '$number',
                    style: context.type.footnote.copyWith(
                      color: context.colors.ink,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: VaultSpace.sm),
              Expanded(
                child: Text(
                  title,
                  style: context.type.body.copyWith(color: context.colors.ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
