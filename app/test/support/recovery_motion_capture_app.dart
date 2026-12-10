// Debug-only presentation evidence. Actors publish fixed non-mnemonic canaries;
// this entrypoint never opens custody, reads a device phrase or verifies a PIN.
import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/recovery/state/quiz_display_controller.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';

import 'quiz_display_actor.dart';
import 'word_display_actor.dart';

void main() {
  if (const bool.fromEnvironment('dart.vm.product')) {
    throw StateError('Public presentation fixture requires Debug');
  }
  WidgetsFlutterBinding.ensureInitialized();
  final key = GlobalKey<_CaptureState>();
  registerExtension('ext.vault.recoveryMotion', (_, parameters) async {
    return ServiceExtensionResponse.result(
      jsonEncode(await key.currentState!.run(parameters)),
    );
  });
  runApp(_Capture(key: key));
}

class _Capture extends StatefulWidget {
  const _Capture({super.key});
  @override
  State<_Capture> createState() => _CaptureState();
}

class _CaptureState extends State<_Capture> {
  final _privacy = PlatformCredentialOperationClient();
  WordDisplayActor? _wordActor;
  WordDisplayController? _words;
  QuizDisplayActor? _quizActor;
  QuizDisplayController? _quiz;
  String _mode = 'setup';
  bool _reduced = false;
  double _scale = 1;

  String? _renderedHeading() {
    String? result;
    void visit(Element element) {
      final widget = element.widget;
      final text = widget is Text
          ? widget.data
          : widget is Semantics
          ? widget.properties.label
          : null;
      if (text != null && RegExp(r'^Select word [0-9]+$').hasMatch(text)) {
        result = text;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return result;
  }

  @override
  void initState() {
    super.initState();
    _privacy.privacyCovers.listen((cover) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_privacy.ready(cover));
      });
      WidgetsBinding.instance.scheduleFrame();
    });
    unawaited(_privacy.attach());
  }

  void _clear() {
    _words?.dispose();
    _quiz?.dispose();
    final actor = _wordActor;
    final held = actor?.heldConsume;
    if (held != null && !held.isCompleted && actor?.delivered != null) {
      held.complete(actor!.delivered!);
    }
    final advance = _quizActor?.heldAdvance;
    if (advance != null && !advance.isCompleted) {
      // Public late reply is disposed by the retired controller.
      advance.complete(publicQuizChoices(quizFrame()));
    }
    if (actor != null) unawaited(actor.dispose());
    if (_quizActor != null) unawaited(_quizActor!.dispose());
    _words = null;
    _quiz = null;
    _wordActor = null;
    _quizActor = null;
  }

  void _reveal() {
    final actor = _wordActor;
    if (actor?.delivered == null || actor!.heldConsume!.isCompleted) {
      throw StateError('Public word read is not pending');
    }
    actor.heldConsume!.complete(actor.delivered!);
  }

  Future<Map<String, Object?>> run(Map<String, String> parameters) async {
    switch (parameters['action']) {
      case 'setup':
      case 'settings':
        _clear();
        _mode = parameters['action']!;
        final actor = _wordActor = WordDisplayActor()
          ..heldConsume = Completer<WordDisplayReply>();
        _words = WordDisplayController(
          actor,
          _mode == 'setup'
              ? WordDisplayRequest.setup('b' * 64, 1, 3)
              : WordDisplayRequest.phrase('c' * 64),
          cancelNative: actor.cancel,
          isCurrent: () => mounted,
        );
        setState(() {});
        unawaited(_words!.run());
      case 'reveal':
        _reveal();
      case 'quiz':
        _clear();
        _mode = 'quiz';
        final actor = _quizActor = QuizDisplayActor();
        final quiz = _quiz = QuizDisplayController(
          client: actor,
          initial: quizFrame(
            round: int.tryParse(parameters['round'] ?? '') ?? 1,
          ),
          isCurrent: () => mounted,
          cancelNative: actor.cancel,
          onFailure: (_) async {},
          onComplete: (_) {},
        );
        setState(() {});
        await quiz.run();
      case 'correct':
      case 'wrong':
        final actor = _quizActor!;
        actor.feedback = parameters['action'] == 'wrong'
            ? QuizFeedback.wrong
            : QuizFeedback.correct;
        actor.heldAdvance = Completer<QuizDisplayReply>();
        await _quiz!.choose(1);
      case 'next':
        final actor = _quizActor!;
        final current = _quiz!.frame;
        final answer = actor.lastAnswer!;
        final held = actor.heldAdvance!;
        actor.heldAdvance = null;
        actor.lastAnswer = null;
        held.complete(
          publicQuizChoices(
            quizFrame(
              revision: current.revision! + 1,
              round:
                  current.round! +
                  (answer.feedback == QuizFeedback.correct ? 1 : 0),
              tries: answer.triesLeft,
            ),
          ),
        );
      case 'reduced':
        setState(() => _reduced = parameters['value'] == 'true');
      case 'scale':
        setState(() => _scale = double.parse(parameters['value']!));
      case 'close':
        await _words?.close();
        await _quiz?.close();
    }
    return {
      'publicFixtureOnly': true,
      'mode': _mode,
      'wordReadCount': _wordActor?.reads.length,
      'hasWords': _words?.words != null,
      'round': _quiz?.frame.round,
      'nativeFrameTries': _quiz?.answer?.triesLeft ?? _quiz?.frame.triesLeft,
      'canChoose': _quiz?.canChoose,
      'renderedHeading': _renderedHeading(),
      'reduced': _reduced,
    };
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: _reduced,
        textScaler: TextScaler.linear(_scale),
      ),
      child: child!,
    ),
    home: _quiz != null
        ? QuizDisplayScreen(key: ObjectKey(_quiz), controller: _quiz!)
        : _words == null
        ? const SetupBackupIntroductionScreen(onShowWords: null, onBack: null)
        : WordDisplayScreen(
            key: ObjectKey(_words),
            controller: _words!,
            onClose: () => unawaited(_words!.close()),
            onContinue: _mode == 'setup'
                ? () => unawaited(_words!.close())
                : null,
            vaultLabel: _mode == 'settings' ? 'Public fixture vault' : null,
            preparing: _mode == 'setup'
                ? SetupBackupIntroductionScreen(
                    onShowWords: _reveal,
                    onBack: null,
                  )
                : WordDisplayScreen.concealed(
                    onClose: () => unawaited(_words!.close()),
                    vaultLabel: 'Public fixture vault',
                  ),
          ),
  );

  @override
  void dispose() {
    _clear();
    _privacy.dispose();
    super.dispose();
  }
}
