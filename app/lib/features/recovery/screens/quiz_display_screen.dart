import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import '../../../core/design/haptics.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/quiz_display_contract.dart';
import '../../../core/native/word_display_contract.dart';
import '../../setup/native/recovery_client.dart';
import '../../setup/state/setup_flow_controller.dart';
import '../state/quiz_display_controller.dart';
import 'word_display_screen.dart';

String quizTries(int remaining) =>
    remaining == 1 ? '1 wrong pick left' : '$remaining wrong picks left';

class QuizDisplayScreen extends StatefulWidget {
  const QuizDisplayScreen({
    super.key,
    required this.controller,
    this.preparing,
  });
  final QuizDisplayController controller;
  final Widget? preparing;
  @override
  State<QuizDisplayScreen> createState() => _QuizDisplayScreenState();
}

class _QuizDisplayScreenState extends State<QuizDisplayScreen> {
  QuizAnswered? _announced;
  int _shake = 0;
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  void _changed() {
    final answer = widget.controller.answer;
    if (answer != null && !identical(answer, _announced)) {
      _announced = answer;
      if (answer.feedback == QuizFeedback.wrong) {
        _shake++;
        unawaited(Haptics.error());
        unawaited(
          SemanticsService.sendAnnouncement(
            View.of(context),
            quizTries(answer.triesLeft),
            Directionality.of(context),
          ),
        );
      } else {
        Haptics.select();
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _announced = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final current = controller.choices;
    final owner = current?.disposed == false ? current : null;
    if (owner == null && !controller.hasPublished && widget.preparing != null) {
      return widget.preparing!;
    }
    final frame = controller.frame;
    final answer = controller.answer;
    Widget options = Column(
      children: [
        for (var i = 0; i < 5; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _QuizOption(
            key: ValueKey(('quiz-option', frame.revision, i + 1)),
            owner: owner,
            position: i,
            feedback: controller.selected == i + 1 ? answer?.feedback : null,
            onChoose: owner == null
                ? null
                : () => unawaited(controller.choose(i + 1)),
          ),
        ],
      ],
    );
    if (!VaultMotion.reduced(context)) {
      options = Shaker(trigger: _shake, child: options);
    }
    return Semantics(
      identifier: controller.canChoose
          ? 'vault.quizDisplay.ready'
          : answer == null
          ? 'vault.quizDisplay.pending'
          : 'vault.quizDisplay.feedback',
      container: true,
      explicitChildNodes: true,
      child: StepScaffold(
        progress: SetupStage.backup.at(.08 + .92 * (frame.round! - 1) / 24),
        title: 'Select word ${frame.round}',
        subtitle:
            'Find it on your paper.\nAfter 3 wrong picks, the check restarts.',
        headingGap: 44,
        animateContent: false,
        handlesSystemBack: false,
        onBack: () => unawaited(controller.close()),
        content: [
          options,
          const SizedBox(height: 20),
          Center(
            child: Text(
              quizTries(answer?.triesLeft ?? frame.triesLeft!),
              key: const ValueKey('vault.quizDisplay.tries'),
              textAlign: TextAlign.center,
              style: context.type.headline.copyWith(
                color: answer?.feedback == QuizFeedback.wrong
                    ? context.colors.danger
                    : context.colors.inkSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuizOption extends StatelessWidget {
  const _QuizOption({
    super.key,
    required this.owner,
    required this.position,
    required this.feedback,
    required this.onChoose,
  });
  final OwnedQuizChoices? owner;
  final int position;
  final QuizFeedback? feedback;
  final VoidCallback? onChoose;
  @override
  Widget build(BuildContext context) {
    final current = owner;
    final words = current?.disposed == false ? current : null;
    final choose = words == null ? null : onChoose;
    final colors = context.colors;
    final correct = feedback == QuizFeedback.correct;
    final ink = feedback == null
        ? colors.ink
        : correct
        ? colors.ok
        : colors.danger;
    // Keep action semantics unchanged while the controller fences duplicate taps.
    // Native feedback changes only the drawable, not the option's AX result state.
    return Semantics(
      identifier: words == null
          ? null
          : 'vault.quizDisplay.option.${position + 1}',
      container: true,
      button: words != null,
      sortKey: OrdinalSortKey(position.toDouble()),
      label: words == null
          ? null
          : Theme.of(context).platform == TargetPlatform.iOS
          ? words.word(position)
          : 'Option ${position + 1}',
      onTap: choose,
      excludeSemantics: true,
      child: FocusableActionDetector(
        enabled: words != null,
        includeFocusSemantics: false,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              choose?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: choose,
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          child: Container(
            constraints: const BoxConstraints(minHeight: 58),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: feedback == null
                  ? colors.surface
                  : correct
                  ? colors.okSoft
                  : colors.dangerSoft,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: feedback == null ? colors.hairline : ink,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: words == null
                      ? SizedBox(
                          height:
                              MediaQuery.textScalerOf(context).scale(19) *
                              (context.type.headline.height ?? 1.3),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Container(
                              width: 64,
                              height: 8,
                              color: colors.ink.withValues(alpha: .16),
                            ),
                          ),
                        )
                      : Text(
                          words.word(position),
                          style: context.type.headline.copyWith(
                            fontSize: 19,
                            letterSpacing: -.2,
                            color: ink,
                          ),
                        ),
                ),
                const SizedBox(width: 12),
                Icon(
                  feedback == null
                      ? VaultIcons.chevronRight
                      : correct
                      ? VaultIcons.check
                      : VaultIcons.close,
                  color: feedback == null ? colors.inkSecondary : ink,
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SetupQuizDisplayScreen extends StatefulWidget {
  const SetupQuizDisplayScreen({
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
  State<SetupQuizDisplayScreen> createState() => _SetupQuizDisplayScreenState();
}

class _SetupQuizDisplayScreenState extends State<SetupQuizDisplayScreen> {
  QuizDisplayController? _quiz;
  VoidCallback? _unregister;
  @override
  void initState() {
    super.initState();
    final client = widget.client;
    if (client is! QuizDisplayClient) {
      scheduleMicrotask(() {
        if (mounted) {
          unawaited(
            widget.flow.failQuiz(
              widget.frame,
              const NativeFailure('recovery_unavailable'),
            ),
          );
        }
      });
      return;
    }
    final quiz = _quiz = QuizDisplayController(
      client: client,
      initial: widget.frame,
      isCurrent: () => mounted && widget.flow.ownsQuiz(widget.frame),
      cancelNative: widget.flow.cancel,
      onFailure: (failure) => widget.flow.failQuiz(widget.frame, failure),
      onComplete: (frame) => widget.flow.completeQuiz(widget.frame, frame),
      onPublished: () => widget.flow.quizPublished(widget.frame),
    );
    _unregister = widget.registerWordRetirement?.call(quiz.retire);
    unawaited(quiz.run());
  }

  @override
  void dispose() {
    _unregister?.call();
    _quiz?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preparing = WordDisplayScreen.concealed(
      onClose: () => unawaited(widget.flow.cancel()),
      onContinue: () {},
      showBiometricReminder: widget.flow.biometricReminder,
    );
    return _quiz == null
        ? preparing
        : QuizDisplayScreen(controller: _quiz!, preparing: preparing);
  }
}
