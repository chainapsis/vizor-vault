import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/badge_note.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/word_display_contract.dart';
import '../../../core/native/quiz_display_contract.dart';
import '../../setup/native/recovery_client.dart';
import '../../setup/state/setup_flow_controller.dart';
import '../../setup/screens/setup_backup_screens.dart';
import '../state/word_display_controller.dart';

/// Renders a read-only display without word semantics or outgoing snapshots.
class WordDisplayScreen extends StatelessWidget {
  const WordDisplayScreen({
    super.key,
    required this.controller,
    required this.onClose,
    this.onContinue,
    this.vaultLabel,
    this.showBiometricReminder = false,
    this.preparing,
  });
  const WordDisplayScreen.concealed({
    super.key,
    required this.onClose,
    this.onContinue,
    this.vaultLabel,
    this.showBiometricReminder = false,
  }) : controller = null,
       preparing = null;
  final WordDisplayController? controller;
  final VoidCallback onClose;
  final VoidCallback? onContinue;
  final String? vaultLabel;
  final bool showBiometricReminder;
  final Widget? preparing;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller]),
    builder: (context, _) {
      final current = controller?.words;
      final hasPublished = controller == null || controller!.hasPublished;
      final words = current?.disposed == false ? current : null;
      if (words == null && !hasPublished && preparing != null) {
        return preparing!;
      }
      return StepScaffold(
        progress: onContinue == null ? null : SetupStage.backup.at(.08),
        eyebrow: vaultLabel,
        title: 'Your secret passphrase',
        subtitle: onContinue == null
            ? null
            : 'Write these 24 words on paper, in order.',
        animateContent: false,
        handlesSystemBack: false,
        onBack: onClose,
        navigationControl: onContinue == null
            ? BackChevron(
                onPressed: onClose,
                identifier: 'vault.wordDisplay.close',
                semanticLabel: 'Hide secret passphrase',
              )
            : null,
        content: [
          const Text(
            'Accessibility reads word positions only, never the words.',
          ),
          const SizedBox(height: 16),
          if (showBiometricReminder) ...[
            const BadgeNote(
              icon: VaultIcons.shield,
              text: 'You can turn this on later in Settings › Unlock method.',
            ),
            const SizedBox(height: 16),
          ],
          DecoratedBox(
            decoration: BoxDecoration(
              color: context.colors.darkCard,
              borderRadius: BorderRadius.circular(28),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final scale = math.max(
                    1.0,
                    MediaQuery.textScalerOf(context).scale(17) / 17,
                  );
                  final columns = ((bounds.maxWidth + 12) / (80 * scale + 12))
                      .floor()
                      .clamp(1, 3);
                  return Column(
                    children: [
                      for (var row = 0; row < (24 / columns).ceil(); row++)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var col = 0; col < columns; col++) ...[
                              if (col > 0) const SizedBox(width: 12),
                              Expanded(
                                child: row * columns + col >= 24
                                    ? const SizedBox()
                                    : Semantics(
                                        container: true,
                                        sortKey: OrdinalSortKey(
                                          (row * columns + col).toDouble(),
                                        ),
                                        label: words == null
                                            ? null
                                            : 'Word ${row * columns + col + 1}',
                                        identifier: words == null
                                            ? null
                                            : 'vault.wordDisplay.position.${row * columns + col + 1}',
                                        excludeSemantics: true,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 12,
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${row * columns + col + 1}',
                                                style: context.type.footnote
                                                    .copyWith(
                                                      color: context
                                                          .colors
                                                          .onDarkCard
                                                          .withValues(
                                                            alpha: .6,
                                                          ),
                                                    ),
                                              ),
                                              if (words != null)
                                                _OwnedWordText(
                                                  owner: words,
                                                  position: row * columns + col,
                                                )
                                              else
                                                const _ConcealedWord(),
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
            ),
          ),
          const SizedBox(height: 20),
          BadgeNote(
            icon: VaultIcons.shield,
            text: onContinue == null
                ? 'Anyone who sees these words can take your funds.'
                : 'Never type these words into another phone or app.',
          ),
        ],
        actions: [
          VaultButton(
            identifier: onContinue == null
                ? 'vault.wordDisplay.done'
                : 'vault.wordDisplay.continue',
            label: onContinue == null ? 'Hide' : 'I wrote them down',
            onPressed: onContinue == null
                ? onClose
                : words == null
                ? null
                : onContinue,
          ),
        ],
      );
    },
  );
}

/// Constant geometry after the word owner has already been wiped.
class _ConcealedWord extends StatelessWidget {
  const _ConcealedWord();
  @override
  Widget build(BuildContext context) => SizedBox(
    height:
        MediaQuery.textScalerOf(context).scale(context.type.word.fontSize!) *
        (context.type.word.height ?? 1.25),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        width: 56,
        height: 8,
        color: context.colors.onDarkCard.withValues(alpha: .16),
      ),
    ),
  );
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

class SetupWordDisplayScreen extends StatefulWidget {
  const SetupWordDisplayScreen({
    super.key,
    required this.client,
    required this.flow,
    required this.frame,
    this.registerWordRetirement,
  });
  final WordDisplayClient client;
  final SetupFlowController flow;
  final SetupFlowSnapshot frame;
  final VoidCallback Function(VoidCallback)? registerWordRetirement;
  @override
  State<SetupWordDisplayScreen> createState() => _SetupWordDisplayScreenState();
}

class _SetupWordDisplayScreenState extends State<SetupWordDisplayScreen> {
  VoidCallback? _unregisterWords;
  late final _words = WordDisplayController(
    widget.client,
    WordDisplayRequest.setup(
      widget.frame.id,
      widget.frame.generation,
      widget.frame.revision!,
    ),
    cancelNative: () => widget.flow.cancelWordDisplay(widget.frame),
    beforeFailureCleanup: (failure) =>
        widget.flow.recordWordDisplayFailure(widget.frame, failure),
    isCurrent: () =>
        mounted && identical(widget.flow.publicFrame, widget.frame),
    onPublished: () => widget.flow.wordsPublished(widget.frame),
  );
  @override
  void initState() {
    super.initState();
    _unregisterWords = widget.registerWordRetirement?.call(_words.retire);
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final end = await _words.run();
      if (end.reason != WordDisplayEnd.continued) {
        await widget.flow.cancelWordDisplay(widget.frame);
      }
    } on NativeFailure catch (failure) {
      await widget.flow.failWordDisplay(widget.frame, failure);
    }
  }

  void _continue() {
    unawaited(
      widget.flow.startQuiz(widget.frame, () async {
        final client = widget.client;
        if (client is! QuizDisplayClient) {
          throw const NativeFailure('recovery_unavailable');
        }
        await _words.releaseForQuiz(client);
      }),
    );
  }

  @override
  void dispose() {
    _unregisterWords?.call();
    _words.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WordDisplayScreen(
    controller: _words,
    onClose: () => unawaited(_words.close()),
    onContinue: _continue,
    showBiometricReminder: widget.flow.biometricReminder,
    preparing:
        widget.flow.wordPreparationPhase == SetupFlowPhase.backupExhausted
        ? const SetupBackupExhaustedScreen(onShowWords: null)
        : SetupBackupIntroductionScreen(
            onShowWords: null,
            onBack: null,
            showBiometricReminder: widget.flow.biometricReminder,
          ),
  );
}
