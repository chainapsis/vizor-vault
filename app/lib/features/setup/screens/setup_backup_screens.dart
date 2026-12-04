import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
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
      headingGap: 20,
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
  Widget build(BuildContext context) => ResultScaffold(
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
  Widget build(BuildContext context) => ResultScaffold(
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
  Widget build(BuildContext context) {
    final onCard = context.colors.onDarkCard;
    final scaler = MediaQuery.textScalerOf(context);
    final numberHeight = scaler.scale(16) * 21 / 16;
    final wordHeight = scaler.scale(17) * 22 / 17;
    final cellHeight = math.max(
      44.0,
      (numberHeight + wordHeight + 1).ceilToDouble(),
    );
    return ExcludeSemantics(
      child: DecoratedBox(
        key: const ValueKey('setup-backup-card'),
        decoration: ShapeDecoration(
          color: context.colors.darkCard,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(28),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 5),
                child: Text(
                  'Words 1–24',
                  style: context.type.footnote.copyWith(
                    fontWeight: FontWeight.w600,
                    color: onCard.withValues(alpha: .6),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, bounds) {
                  // Mirror the native read-only grid's width/text-scale policy.
                  // The positions and masks are constants, never secret-derived.
                  final scale = math.max(1.0, scaler.scale(15) / 15);
                  final apple =
                      Theme.of(context).platform == TargetPlatform.iOS;
                  final columns = apple
                      ? ((bounds.maxWidth + 8) / (80 * scale + 8))
                            .floor()
                            .clamp(1, 3)
                      : bounds.maxWidth >= 240 * scale + 32
                      ? 3
                      : bounds.maxWidth >= 160 * scale + 16
                      ? 2
                      : 1;
                  return Column(
                    children: [
                      for (var row = 0; row < (24 / columns).ceil(); row++)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (
                              var column = 0;
                              column < columns;
                              column++
                            ) ...[
                              if (column > 0) const SizedBox(width: 8),
                              Expanded(
                                child: row * columns + column >= 24
                                    ? SizedBox(height: cellHeight)
                                    : SizedBox(
                                        key: ValueKey(
                                          'setup-backup-cell-${row * columns + column + 1}',
                                        ),
                                        height: cellHeight,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            SizedBox(
                                              height: numberHeight,
                                              child: Text(
                                                '${row * columns + column + 1}',
                                                style: context.type.footnote
                                                    .copyWith(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: onCard.withValues(
                                                        alpha: .6,
                                                      ),
                                                    ),
                                              ),
                                            ),
                                            const SizedBox(height: 1),
                                            Expanded(
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  border: Border(
                                                    bottom: BorderSide(
                                                      color: onCard.withValues(
                                                        alpha: .2,
                                                      ),
                                                      width: .5,
                                                    ),
                                                  ),
                                                ),
                                                child: Align(
                                                  alignment: Alignment.topLeft,
                                                  child: Text(
                                                    '******',
                                                    maxLines: 1,
                                                    softWrap: false,
                                                    style: context.type.word
                                                        .copyWith(
                                                          color: onCard
                                                              .withValues(
                                                                alpha: .4,
                                                              ),
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                              ),
                            ],
                          ],
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
