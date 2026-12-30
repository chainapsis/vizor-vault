import 'package:material_ui/material_ui.dart';

import '../../../app/app_controller.dart';
import '../../../app/storage/vault_problem.dart';
import '../../../app/storage/vault_problem_details.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/l10n/vault_l10n.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_button.dart';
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
        ? [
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
        : [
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
    final support = !exposure && controller.guideProblem != null
        ? VaultProblemDetails.content(controller.guideProblem!)
        : null;
    final page = Semantics(
      identifier: VaultSemanticIds.screenRecovery,
      container: true,
      child: StepScaffold(
        navigationTitle: ScreenCopy.recovery,
        onBack: controller.closeRecoveryGuide,
        handlesSystemBack: false,
        title: exposure
            ? ScreenCopy.wordsExposed
            : ScreenCopy.reviewPhoneProblem,
        headingGap: VaultSpace.lg,
        subtitle: exposure
            ? ScreenCopy.restoredWordsRemainExposed
            : ScreenCopy.keepUntilRestoredVerified,
        content: [
          if (controller.guideProblem?.kind ==
              VaultProblemKind.cleanupUncertain)
            Note.caution(ScreenCopy.reopenBeforeProtectedAction),
          GroupCard(
            children: [
              for (final (index, step) in steps.indexed)
                _RecoveryStep(
                  number: index + 1,
                  title: step.$1,
                  detail: step.$2,
                  compact: exposure,
                ),
            ],
          ),
          const SizedBox(height: VaultSpace.md),
          BadgeNote(
            icon: VaultIcons.lock,
            text: ScreenCopy.keepRecoveryWordsOffline,
          ),
          if (support != null) ...[
            const SizedBox(height: VaultSpace.lg),
            VaultSupportDetails(details: support),
          ],
        ],
        actions: [
          if (exposure && controller.canOpenRetirement)
            VaultButton(
              kind: VaultButtonKind.destructive,
              label: ScreenCopy.removeThisVault,
              identifier: VaultSemanticIds.retirementEntry,
              onPressed: controller.openRetirement,
            )
          else if (!exposure && controller.guideFromStorage)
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
            ((exposure
                    ? controller.canOpenRetirement
                    : controller.guideFromStorage)
                ? VaultTaskMinimum.dock
                : 0),
      ),
      child: page,
    );
  }
}

class _RecoveryStep extends StatelessWidget {
  const _RecoveryStep({
    required this.number,
    required this.title,
    required this.detail,
    required this.compact,
  });

  final int number;
  final String title;
  final String detail;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final badgeSize = MediaQuery.textScalerOf(context)
        .scale(26)
        .clamp(26.0, 36.0);
    return Semantics(
      container: true,
      label:
          '${ScreenCopy.numberedStep(number, title)}${vaultLanguage.sentenceEnd}$detail',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: VaultSpace.md,
            vertical: compact ? VaultSpace.sm : VaultSpace.md,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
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
                      fontWeight: FontWeight.w600,
                      color: context.colors.ink,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: VaultSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: context.type.body.copyWith(
                        color: context.colors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      detail,
                      style: context.type.footnote.copyWith(
                        color: context.colors.inkSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
