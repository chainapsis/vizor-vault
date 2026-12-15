import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../recovery/widgets/word_display_surface.dart';
import '../widgets/setup_commit_action.dart';

class SetupBackupIntroductionScreen extends StatelessWidget {
  const SetupBackupIntroductionScreen({
    super.key,
    required this.onShowWords,
    required this.onBack,
    this.surfaceKey,
  });

  final VoidCallback? onShowWords;
  final VoidCallback? onBack;
  final Key? surfaceKey;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the progress bar, action dock and one visible grid row.
    minimum: Size(272, 52 + 74 + MediaQuery.textScalerOf(context).scale(54)),
    child: WordDisplaySurface(
      key: surfaceKey,
      onClose: onBack,
      onPrimary: onShowWords,
      reveal: true,
    ),
  );
}

class SetupBackupExhaustedScreen extends StatelessWidget {
  const SetupBackupExhaustedScreen({super.key, required this.onShowWords});

  final VoidCallback? onShowWords;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the progress bar, retry action and one line of guidance.
    minimum: Size(272, 52 + 74 + MediaQuery.textScalerOf(context).scale(22)),
    child: ResultScaffold(
      progress: SetupStage.backup.at(.08),
      title: 'Check your paper',
      hero: const ResultBadge(tone: ResultTone.warn),
      detail: 'Three choices were wrong. Vizor Vault shows your 24 words again and restarts from word 1.',
      showBack: false,
      handlesSystemBack: false,
      actions: [
        _PublicWidth(
          child: VaultButton(
            identifier: VaultSemanticIds.setupBackupShowWordsAgain,
            label: 'Show my words',
            onPressed: onShowWords,
          ),
        ),
      ],
    ),
  );
}

class SetupBackupConfirmedScreen extends StatelessWidget {
  const SetupBackupConfirmedScreen({
    super.key,
    required this.saving,
    required this.onSave,
    required this.onBack,
  });

  final bool saving;
  final VoidCallback? onSave;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the progress bar, save action and one line of guidance.
    minimum: Size(272, 52 + 74 + MediaQuery.textScalerOf(context).scale(22)),
    child: ResultScaffold(
      progress: SetupStage.backup.at(1),
      title: 'Backup confirmed',
      hero: const ResultBadge(tone: ResultTone.ok),
      detail: 'Protect your vault on this device to finish setup. Keep your written backup somewhere safe.',
      showBack: !saving && onBack != null,
      onBack: saving ? null : onBack,
      handlesSystemBack: false,
      actions: [
        _PublicWidth(
          child: SetupCommitAction.save(busy: saving, onPressed: onSave),
        ),
      ],
    ),
  );
}

class _PublicWidth extends StatelessWidget {
  const _PublicWidth({required this.child});

  final Widget child;
  static const maxWidth = 520.0;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}
