import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/native/word_display_contract.dart';

/// Keeps the public frame fixed while its read-only card changes content.
class WordDisplaySurface extends StatelessWidget {
  const WordDisplaySurface({
    super.key,
    this.words,
    required this.onClose,
    required this.onPrimary,
    this.setup = true,
    this.reveal = false,
    this.vaultLabel,
    this.showBiometricReminder = false,
  });
  final OwnedWordDisplay? words;
  final VoidCallback? onClose;
  final VoidCallback? onPrimary;
  final bool setup, reveal, showBiometricReminder;
  final String? vaultLabel;

  @override
  Widget build(BuildContext context) {
    final protectionInScroll =
        MediaQuery.textScalerOf(context).scale(16) > 20 ||
        MediaQuery.sizeOf(context).height < 700;
    final protection = BadgeNote(
      icon: VaultIcons.shield,
      text: setup
          ? 'Never type these words into another phone or app.'
          : 'Anyone who sees these words can take your funds.',
    );
    return StepScaffold(
      progress: setup ? SetupStage.backup.at(.08) : null,
      eyebrow: vaultLabel,
      title: 'Your secret passphrase',
      titleMaxWidth: 520,
      subtitle: setup ? 'Write these 24 words on paper, in order.' : null,
      headingGap: 20,
      showBack: onClose != null,
      onBack: onClose,
      handlesSystemBack: false,
      animateContent: false,
      animateHeading: false,
      navigationControl: setup
          ? null
          : BackChevron(
              onPressed: onClose,
              identifier: 'vault.wordDisplay.close',
              semanticLabel: 'Hide secret passphrase',
            ),
      content: [
        _WordWidth(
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
              RecoveryWordCard(owner: words),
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
          _WordWidth(
            child: Padding(
              padding: const EdgeInsets.only(bottom: VaultSpace.sm),
              child: protection,
            ),
          ),
        _WordWidth(
          child: VaultButton(
            identifier: reveal
                ? VaultSemanticIds.setupBackupRevealWords
                : setup
                ? 'vault.wordDisplay.continue'
                : 'vault.wordDisplay.done',
            label: reveal
                ? 'Show words'
                : setup
                ? 'I wrote them down'
                : 'Hide',
            onPressed: onPrimary,
          ),
        ),
      ],
    );
  }
}

class _WordWidth extends StatelessWidget {
  const _WordWidth({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: child,
    ),
  );
}

/// One card geometry for public masks and the current disposable word owner.
class RecoveryWordCard extends StatelessWidget {
  const RecoveryWordCard({super.key, this.owner});
  final OwnedWordDisplay? owner;

  @override
  Widget build(BuildContext context) {
    final words = owner?.disposed == false ? owner : null;
    final onCard = context.colors.onDarkCard;
    final scaler = MediaQuery.textScalerOf(context);
    final numberHeight = scaler.scale(16) * 21 / 16;
    final wordHeight = scaler.scale(17) * 22 / 17;
    final cellHeight = math.max(
      44.0,
      (numberHeight + wordHeight + 1).ceilToDouble(),
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Accessibility reads word positions only, never the words.',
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
                child: ExcludeSemantics(
                  child: Text(
                    'Words 1–24',
                    style: context.type.footnote.copyWith(
                      fontWeight: FontWeight.w600,
                      color: onCard.withValues(alpha: .6),
                    ),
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
                                    : Semantics(
                                        container: true,
                                        sortKey: OrdinalSortKey(
                                          (row * columns + column).toDouble(),
                                        ),
                                        label: words == null
                                            ? null
                                            : 'Word ${row * columns + column + 1}',
                                        identifier: words == null
                                            ? null
                                            : 'vault.wordDisplay.position.${row * columns + column + 1}',
                                        excludeSemantics: true,
                                        child: SizedBox(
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
                                                        color: onCard
                                                            .withValues(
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
                                                        color: onCard
                                                            .withValues(
                                                              alpha: .2,
                                                            ),
                                                        width: .5,
                                                      ),
                                                    ),
                                                  ),
                                                  child: Align(
                                                    alignment:
                                                        Alignment.topLeft,
                                                    child: words != null
                                                        ? _OwnedWordText(
                                                            owner: words,
                                                            position:
                                                                row * columns +
                                                                column,
                                                          )
                                                        : Text(
                                                            '******',
                                                            maxLines: 1,
                                                            softWrap: false,
                                                            style: context
                                                                .type
                                                                .word
                                                                .copyWith(
                                                                  color: onCard
                                                                      .withValues(
                                                                        alpha:
                                                                            .4,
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

// Widgets retain an owner/position rather than a word-bearing Text widget.
// Immutable text-layout and engine residue remain the accepted W weakening.
class _OwnedWordText extends StatelessWidget {
  const _OwnedWordText({required this.owner, required this.position});
  final OwnedWordDisplay owner;
  final int position;
  @override
  Widget build(BuildContext context) {
    final style = context.type.word.copyWith(color: context.colors.onDarkCard);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        if (owner.disposed) return const SizedBox.shrink();
        final measure = TextPainter(
          text: TextSpan(text: owner.word(position), style: style),
          textDirection: direction,
          textScaler: scaler,
        );
        late double height;
        try {
          measure.layout(maxWidth: bounds.maxWidth);
          height = measure.height;
        } finally {
          measure.text = null;
          measure.dispose();
        }
        return SizedBox(
          height: height,
          width: bounds.maxWidth,
          child: CustomPaint(
            painter: _OwnedWordPainter(
              owner,
              position,
              style,
              scaler,
              direction,
            ),
          ),
        );
      },
    );
  }
}

class _OwnedWordPainter extends CustomPainter {
  _OwnedWordPainter(
    this.owner,
    this.position,
    this.style,
    this.scaler,
    this.direction,
  );
  final OwnedWordDisplay owner;
  final int position;
  final TextStyle style;
  final TextScaler scaler;
  final TextDirection direction;
  @override
  void paint(Canvas canvas, Size size) {
    if (owner.disposed) return;
    final text = TextPainter(
      text: TextSpan(text: owner.word(position), style: style),
      textDirection: direction,
      textScaler: scaler,
    );
    try {
      text.layout(maxWidth: size.width);
      text.paint(canvas, Offset.zero);
    } finally {
      text.text = null;
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_OwnedWordPainter old) =>
      !identical(owner, old.owner) ||
      position != old.position ||
      style != old.style ||
      scaler != old.scaler ||
      direction != old.direction;
}
