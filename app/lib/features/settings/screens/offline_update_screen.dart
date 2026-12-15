import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

/// Platform-specific instructions. This screen never leaves Vault or
/// performs an update.
class OfflineUpdateScreen extends StatelessWidget {
  const OfflineUpdateScreen({
    super.key,
    required this.onDone,
    this.handlesSystemBack = false,
  });

  final VoidCallback onDone;
  final bool handlesSystemBack;

  @override
  Widget build(BuildContext context) {
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final steps = ios
        ? ScreenCopy.iosOfflineUpdateSteps
        : ScreenCopy.androidOfflineUpdateSteps;
    final page = VaultIdentifiedSemantics(
      identifier: VaultSemanticIds.screenOfflineUpdate,
      child: StepScaffold(
        onBack: onDone,
        handlesSystemBack: handlesSystemBack,
        content: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: VaultAppIcon(size: LogoSize.lm)),
              const SizedBox(height: 16),
              Text(
                ios
                    ? ScreenCopy.iosOfflineUpdateSource
                    : ScreenCopy.androidOfflineUpdateSource,
                textAlign: TextAlign.center,
                style: context.type.footnote.copyWith(
                  color: context.colors.inkSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Semantics(
                header: true,
                child: BalancedText(
                  ScreenCopy.offlineUpdate,
                  textAlign: TextAlign.center,
                  style: context.type.title2.copyWith(
                    color: context.colors.ink,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              BalancedText(
                ios
                    ? ScreenCopy.iosOfflineUpdateSummary
                    : ScreenCopy.androidOfflineUpdateSummary,
                textAlign: TextAlign.center,
                style: context.type.callout.copyWith(
                  color: context.colors.inkSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          GroupCard(
            dividerIndent: 60,
            children: [
              for (var i = 0; i < steps.length; i++)
                _UpdateStep(
                  number: i + 1,
                  title: steps[i].title,
                  detail: steps[i].detail,
                ),
            ],
          ),
        ],
        actions: [
          VaultButton(
            label: ScreenCopy.done,
            identifier: VaultSemanticIds.offlineUpdateDone,
            onPressed: onDone,
          ),
        ],
      ),
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Reserve the Back bar, Done dock and a scrollable part of the guide.
      minimum: Size(272, 52 + 74 + MediaQuery.textScalerOf(context).scale(54)),
      child: page,
    );
  }
}

class _UpdateStep extends StatelessWidget {
  const _UpdateStep({
    required this.number,
    required this.title,
    required this.detail,
  });

  final int number;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    return Semantics(
      container: true,
      label: 'Step $number',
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
              child: ExcludeSemantics(
                child: Text(
                  '$number',
                  style: type.headline.copyWith(
                    color: colors.ink,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(title, style: type.headline),
                  ),
                  const SizedBox(height: 3),
                  BalancedText(
                    detail,
                    style: type.callout.copyWith(color: colors.inkSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
