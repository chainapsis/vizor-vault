import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

/// Platform-specific instructions. This screen never leaves Vault or
/// performs an update.
class OfflineUpdateScreen extends StatelessWidget {
  const OfflineUpdateScreen({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final steps = ios
        ? ScreenCopy.iosOfflineUpdateSteps
        : ScreenCopy.androidOfflineUpdateSteps;
    return VaultIdentifiedSemantics(
      identifier: VaultSemanticIds.screenOfflineUpdate,
      child: StepScaffold(
        hero: const VaultAppIcon(size: LogoSize.lm),
        eyebrow: ios
            ? ScreenCopy.iosOfflineUpdateSource
            : ScreenCopy.androidOfflineUpdateSource,
        title: ScreenCopy.offlineUpdate,
        subtitle: ios
            ? ScreenCopy.iosOfflineUpdateSummary
            : ScreenCopy.androidOfflineUpdateSummary,
        onBack: onDone,
        handlesSystemBack: false,
        content: [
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
                child: Text('$number', style: type.headline),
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
                  Text(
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
