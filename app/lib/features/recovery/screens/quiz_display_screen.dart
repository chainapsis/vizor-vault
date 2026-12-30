import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/haptics.dart';
import '../../../core/design/motion/shaker.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/quiz_display_contract.dart';
import '../../../core/native/word_display_contract.dart';
import '../../setup/native/recovery_client.dart';
import '../../setup/state/setup_flow_controller.dart';
import '../state/quiz_display_controller.dart';
import 'word_display_screen.dart';
import '../../../core/l10n/vault_l10n.dart';

String quizTries(int remaining) => l10n.quizTries(remaining, '$remaining');

/// Stands where a [Roll] goes, so each language puts the number in its place.
const _rollSlot = '\uFFFC';

class QuizDisplayScreen extends StatefulWidget {
  const QuizDisplayScreen({
    super.key,
    required this.controller,
    this.preparing,
    this.onBack,
    this.allowBack = true,
  });
  final QuizDisplayController controller;
  final Widget? preparing;
  final VoidCallback? onBack;
  final bool allowBack;
  @override
  State<QuizDisplayScreen> createState() => _QuizDisplayScreenState();
}

class _QuizDisplayScreenState extends State<QuizDisplayScreen>
    with SingleTickerProviderStateMixin {
  QuizAnswered? _announced;
  int _shake = 0;
  late final AnimationController _wordsEntrance;
  late final Animation<double> _wordsOpacity;
  OwnedQuizChoices? _visibleChoices;
  late int _triesLeft;
  @override
  void initState() {
    super.initState();
    _visibleChoices = widget.controller.choices;
    _triesLeft =
        widget.controller.answer?.triesLeft ??
        widget.controller.frame.triesLeft!;
    _wordsEntrance = AnimationController(
      vsync: this,
      duration: VaultMotion.quizEntry,
      value: _visibleChoices == null ? 0 : 1,
    );
    _wordsOpacity = _wordsEntrance.drive(
      CurveTween(curve: VaultMotion.easeOut),
    );
    widget.controller.addListener(_changed);
  }

  void _changed() {
    final controller = widget.controller;
    final answer = controller.answer;
    final choices = controller.choices;
    if (answer != null) {
      _triesLeft = answer.triesLeft;
    } else if (choices != null && !choices.disposed) {
      _triesLeft = controller.frame.triesLeft!;
    }
    if (!identical(choices, _visibleChoices)) {
      _visibleChoices = choices;
      if (choices == null) {
        _wordsEntrance.stop();
        _wordsEntrance.value = 0;
      } else if (controller.hasWrongPicks || VaultMotion.reduced(context)) {
        _wordsEntrance.value = 1;
      } else {
        _wordsEntrance.forward(from: 0);
      }
    }
    if (answer != null && !identical(answer, _announced)) {
      _announced = answer;
      if (answer.feedback == QuizFeedback.wrong) {
        _shake++;
        unawaited(Haptics.error());
        if (controller.hasPublished &&
            AppPrivacyScope.maybeOf(context)?.covered != true &&
            (WidgetsBinding.instance.lifecycleState == null ||
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed)) {
          unawaited(
            SemanticsService.sendAnnouncement(
              View.of(context),
              quizTries(answer.triesLeft),
              Directionality.of(context),
            ),
          );
        }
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
    _visibleChoices = null;
    _wordsEntrance.dispose();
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
            entrance: _wordsOpacity,
            feedback: controller.selected == i + 1 ? answer?.feedback : null,
            unavailable: controller.isWrongPick(i + 1),
            onChoose: owner == null
                ? null
                : () => unawaited(controller.choose(i + 1)),
          ),
        ],
      ],
    );
    options = Shaker(trigger: _shake, child: options);
    final page = Semantics(
      identifier: controller.canChoose
          ? 'vault.quizDisplay.ready'
          : answer == null
          ? 'vault.quizDisplay.pending'
          : 'vault.quizDisplay.feedback',
      container: true,
      explicitChildNodes: true,
      child: StepScaffold(
        progress: SetupStage.backup.at(.08 + .92 * (frame.round! - 1) / 24),
        headingGap: 0,
        animateContent: false,
        handlesSystemBack: false,
        onBack: widget.allowBack
            ? widget.onBack ?? () => unawaited(controller.close())
            : null,
        content: [
          _QuizHeading(round: frame.round!),
          const SizedBox(height: 44),
          options,
          const SizedBox(height: 20),
          _QuizTries(
            remaining: _triesLeft,
            alert: answer?.feedback == QuizFeedback.wrong,
          ),
        ],
      ),
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Keep the progress bar and one scrollable option in a clear pane.
      minimum: VaultTaskMinimum.withContent(
        context,
        58,
        fixedHeight: VaultTaskMinimum.bar + 2 * VaultSpace.md,
      ),
      child: page,
    );
  }
}

class _QuizHeading extends StatelessWidget {
  const _QuizHeading({required this.round});
  final int round;

  @override
  Widget build(BuildContext context) {
    final style = context.type.title.copyWith(
      color: context.colors.ink,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // Reserve the public two-digit range so 9 → 10 never moves the heading.
    final measure = TextPainter(
      text: TextSpan(text: '24', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final numberWidth = measure.width;
    measure.dispose();
    final [before, after] = l10n.selectWordNumber(_rollSlot).split(_rollSlot);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: const ValueKey('vault.quizDisplay.heading'),
          header: true,
          label: l10n.selectWordNumber('$round'),
          excludeSemantics: true,
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            // Korean writes its counter against the number.
            spacing: before.endsWith(' ') ? 8 : 0,
            children: [
              if (before.isNotEmpty) Text(before.trim(), style: style),
              SizedBox(
                width: numberWidth,
                child: Center(
                  child: Roll(value: round, style: style),
                ),
              ),
              if (after.isNotEmpty) Text(after.trim(), style: style),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          l10n.findItOnYourPaperAfter,
          textAlign: TextAlign.center,
          style: context.type.body.copyWith(color: context.colors.inkSecondary),
        ),
      ],
    );
  }
}

class _QuizTries extends StatelessWidget {
  const _QuizTries({required this.remaining, required this.alert});
  final int remaining;
  final bool alert;

  @override
  Widget build(BuildContext context) {
    final [before, after] = l10n
        .quizTries(remaining, _rollSlot)
        .split(_rollSlot);
    return Semantics(
      key: const ValueKey('vault.quizDisplay.tries'),
      label: quizTries(remaining),
      excludeSemantics: true,
      child: Center(
        child: AnimatedDefaultTextStyle(
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : alert
              ? VaultMotion.press
              : VaultMotion.entrance,
          curve: VaultMotion.easeOut,
          style: context.type.headline.copyWith(
            color: alert ? context.colors.danger : context.colors.inkSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // A trailing space has no width of its own at the end of a line.
              if (before.isNotEmpty) Text(before.replaceAll(' ', '\u00a0')),
              Roll(value: remaining),
              if (after.isNotEmpty) Text(after),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuizOption extends StatefulWidget {
  const _QuizOption({
    super.key,
    required this.owner,
    required this.position,
    required this.entrance,
    required this.feedback,
    required this.unavailable,
    required this.onChoose,
  });
  final OwnedQuizChoices? owner;
  final int position;
  final Animation<double> entrance;
  final QuizFeedback? feedback;
  final bool unavailable;
  final VoidCallback? onChoose;
  @override
  State<_QuizOption> createState() => _QuizOptionState();
}

class _QuizOptionState extends State<_QuizOption> {
  bool _pressed = false;
  void _setPressed(bool value) {
    if (mounted && _pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.owner;
    final position = widget.position;
    final feedback = widget.feedback;
    final current = owner;
    final words = current?.disposed == false ? current : null;
    final unavailable = widget.unavailable;
    final choose = words == null || unavailable ? null : widget.onChoose;
    final colors = context.colors;
    final correct = feedback == QuizFeedback.correct;
    final ink = unavailable
        ? colors.inkSecondary
        : correct
        ? colors.ok
        : colors.ink;
    final label = words == null ? null : l10n.optionNumber(position + 1);
    return Semantics(
      identifier: words == null
          ? null
          : 'vault.quizDisplay.option.${position + 1}',
      container: true,
      button: words != null && !unavailable,
      enabled: unavailable ? false : null,
      sortKey: OrdinalSortKey(position.toDouble()),
      label: unavailable ? l10n.labelUnavailable(label ?? '') : label,
      onTap: choose,
      excludeSemantics: true,
      child: FocusableActionDetector(
        enabled: words != null && !unavailable,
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
          onTapDown: choose == null ? null : (_) => _setPressed(true),
          onTapUp: (_) => _setPressed(false),
          onTapCancel: () => _setPressed(false),
          child: AnimatedScale(
            scale: _pressed && !VaultMotion.reduced(context) ? .98 : 1,
            duration: VaultMotion.reduced(context)
                ? Duration.zero
                : VaultMotion.press,
            curve: VaultMotion.easeOut,
            child: AnimatedContainer(
              duration: words == null || VaultMotion.reduced(context)
                  ? Duration.zero
                  : VaultMotion.quick,
              curve: VaultMotion.easeOut,
              constraints: const BoxConstraints(minHeight: 58),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                color: unavailable
                    ? colors.surfaceSunken
                    : correct
                    ? colors.okSoft
                    : _pressed
                    ? colors.surfaceSunken
                    : colors.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: correct ? ink : colors.hairline),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: words == null
                        ? SizedBox(
                            height:
                                MediaQuery.textScalerOf(context).scale(19) *
                                (context.type.headline.height ?? 1.3),
                          )
                        : FadeTransition(
                            opacity: widget.entrance,
                            child: Text(
                              words.word(position),
                              style: context.type.headline.copyWith(
                                fontSize: 19,
                                letterSpacing: -.2,
                                color: ink,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(width: 12),
                  if (words == null)
                    Icon(
                      VaultIcons.chevronRight,
                      color: colors.inkSecondary,
                      size: 22,
                    )
                  else
                    Swap(
                      duration: VaultMotion.reduced(context)
                          ? Duration.zero
                          : VaultMotion.quick,
                      scale: .8,
                      child: Icon(
                        key: ValueKey(feedback),
                        correct ? VaultIcons.check : VaultIcons.chevronRight,
                        color: correct ? ink : colors.inkSecondary,
                        size: 22,
                      ),
                    ),
                ],
              ),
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
    this.onBack,
  });
  final WordDisplayClient client;
  final SetupFlowController flow;
  final SetupFlowSnapshot frame;
  final VoidCallback Function(VoidCallback)? registerWordRetirement;
  final VoidCallback? onBack;
  @override
  State<SetupQuizDisplayScreen> createState() => _SetupQuizDisplayScreenState();
}

class _SetupQuizDisplayScreenState extends State<SetupQuizDisplayScreen>
    with WidgetsBindingObserver {
  QuizDisplayController? _quiz;
  VoidCallback? _unregister;
  SetupFlowSnapshot? _resumeFrame;
  bool _resuming = false;
  bool _retryResume = false;
  bool _started = false;
  bool _announcementQueued = false;
  PrivacyCoverController? _privacy;
  StreamSubscription<PrivacyCover>? _privacyResume;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _privacyResume = widget.client.privacyCovers.listen((_) {
      unawaited(_resumeDisplay());
    });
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
      onPublished: () {
        widget.flow.quizPublished(widget.frame);
        _announceResume();
      },
      onSuspended: (current) async {
        _resumeFrame = current;
        _resumeDisplay();
      },
    );
    _unregister = widget.registerWordRetirement?.call(quiz.retire);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final privacy = AppPrivacyScope.maybeOf(context);
    if (!identical(privacy, _privacy)) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      privacy?.addListener(_privacyChanged);
    }
    _privacyChanged();
  }

  void _privacyChanged() {
    if (!mounted || _privacy?.covered == true) return;
    if (!_started &&
        (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed)) {
      _started = true;
      unawaited(_quiz?.run());
    }
    unawaited(_resumeDisplay());
    _announceResume();
  }

  void _announceResume() {
    if (!mounted || _announcementQueued || _quiz?.choices?.disposed != false) {
      return;
    }
    _announcementQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _announcementQueued = false;
      if (!mounted ||
          _privacy?.covered == true ||
          _quiz?.choices?.disposed != false ||
          (WidgetsBinding.instance.lifecycleState != null &&
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed) ||
          !widget.flow.takeResumedDisplayAnnouncement(widget.frame)) {
        return;
      }
      final frame = _quiz!.frame;
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          l10n.resumedQuizAnnouncement(
            l10n.selectWordNumber('${frame.round}'),
            quizTries(frame.triesLeft!),
          ),
          Directionality.of(context),
        ),
      );
    });
  }

  Future<void> _resumeDisplay() async {
    final current = _resumeFrame;
    if (!mounted ||
        current == null ||
        _privacy?.covered == true ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    if (_resuming) {
      _retryResume = true;
      return;
    }
    _resuming = true;
    try {
      if (await widget.flow.resumeDisplay(widget.frame, current: current)) {
        _resumeFrame = null;
      }
    } finally {
      _resuming = false;
      if (_retryResume) {
        _retryResume = false;
        unawaited(_resumeDisplay());
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _privacyChanged();
    } else if (state != AppLifecycleState.inactive) {
      _resumeFrame = null;
      if (!_started) {
        _started = true;
        unawaited(_quiz?.close());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privacy?.removeListener(_privacyChanged);
    unawaited(_privacyResume?.cancel());
    _unregister?.call();
    _quiz?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preparing = WordDisplayScreen.concealed(
      onClose: () => unawaited(widget.flow.cancel()),
      onContinue: () {},
    );
    return _quiz == null
        ? preparing
        : QuizDisplayScreen(
            controller: _quiz!,
            preparing: preparing,
            onBack: widget.onBack,
            allowBack: widget.flow.canGoBack,
          );
  }
}
