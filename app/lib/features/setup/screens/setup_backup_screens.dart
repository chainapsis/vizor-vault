import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/grouped.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../widgets/setup_commit_action.dart';

class SetupBackupIntroductionScreen extends StatelessWidget {
  const SetupBackupIntroductionScreen({
    super.key,
    required this.onShowWords,
    required this.onBack,
    this.showBiometricReminder = false,
  });

  final VoidCallback? onShowWords;
  final VoidCallback? onBack;
  final bool showBiometricReminder;

  @override
  Widget build(BuildContext context) {
    final protectionInScroll =
        MediaQuery.textScalerOf(context).scale(16) > 20 ||
        MediaQuery.sizeOf(context).height < 700;
    const protection = BadgeNote(
      icon: VaultIcons.shield,
      text: 'Never type these words into another phone or app.',
    );
    return StepScaffold(
      progress: SetupStage.backup.at(.08),
      title: 'Your secret passphrase',
      titleMaxWidth: _PublicWidth.maxWidth,
      subtitle: 'Write these 24 words on paper, in order.',
      showBack: onBack != null,
      onBack: onBack,
      handlesSystemBack: false,
      content: [
        _PublicWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showBiometricReminder) ...[
                const BadgeNote(
                  mark: WarnMark(),
                  text:
                      'You can turn this on later in Settings › Unlock method.',
                ),
                const SizedBox(height: 16),
              ],
              const _ConcealedPreview(),
              if (protectionInScroll) ...[
                const SizedBox(height: 16),
                protection,
              ],
            ],
          ),
        ),
      ],
      actions: [
        if (!protectionInScroll)
          const _PublicWidth(
            child: Padding(
              padding: EdgeInsets.only(bottom: VaultSpace.sm),
              child: protection,
            ),
          ),
        _PublicWidth(
          child: VaultButton(
            identifier: VaultSemanticIds.setupBackupRevealWords,
            label: 'Show words',
            onPressed: onShowWords,
          ),
        ),
      ],
    );
  }
}

class SetupBackupExhaustedScreen extends StatelessWidget {
  const SetupBackupExhaustedScreen({super.key, required this.onShowWords});

  final VoidCallback? onShowWords;

  @override
  Widget build(BuildContext context) => StepScaffold(
    progress: SetupStage.backup.at(.08),
    title: 'Check your paper',
    titleMaxWidth: _PublicWidth.maxWidth,
    hero: const ResultBadge(tone: ResultTone.warn),
    subtitle: 'Three choices were wrong. Vizor Vault shows your 24 words again and restarts from word 1.',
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
  Widget build(BuildContext context) => StepScaffold(
    progress: SetupStage.backup.at(1),
    title: 'Backup confirmed',
    titleMaxWidth: _PublicWidth.maxWidth,
    hero: const ResultBadge(tone: ResultTone.ok),
    subtitle: 'Protect your vault on this device to finish setup. Keep your written backup somewhere safe.',
    showBack: !saving && onBack != null,
    onBack: saving ? null : onBack,
    handlesSystemBack: false,
    actions: [
      _PublicWidth(
        child: SetupCommitAction.save(busy: saving, onPressed: onSave),
      ),
    ],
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

/// Constant decoration, with no recovery-word or secret-derived inputs.
class _ConcealedPreview extends StatelessWidget {
  const _ConcealedPreview();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: GroupCard(
      children: [
        for (var row = 0; row < 12; row++)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
            child: Row(
              children: [
                for (final position in [row + 1, row + 13])
                  Expanded(
                    child: Row(
                      children: [
                        SizedBox(
                          width: MediaQuery.textScalerOf(context).scale(26),
                          child: Text(
                            '$position',
                            style: context.type.caption.copyWith(
                              color: context.colors.inkTertiary,
                            ),
                          ),
                        ),
                        Flexible(
                          child: Container(
                            width: 58,
                            height: 10,
                            decoration: BoxDecoration(
                              color: context.colors.inkTertiary.withValues(
                                alpha: .2,
                              ),
                              borderRadius: BorderRadius.circular(5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    ),
  );
}
