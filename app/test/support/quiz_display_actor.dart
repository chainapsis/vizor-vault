import 'dart:async';

import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'word_display_actor.dart';

const quizCanaries = ['fixture', 'sample', 'canary', 'public', 'marker'];
SetupFlowSnapshot quizFrame({
  String? id,
  int revision = 10,
  int round = 1,
  int tries = 3,
}) => SetupFlowSnapshot(
  id: id ?? 'b' * 64,
  generation: 7,
  revision: revision,
  phase: SetupFlowPhase.quizReady,
  round: round,
  triesLeft: tries,
);

QuizChoices publicQuizChoices(SetupFlowSnapshot frame) =>
    QuizDisplayReply.parse(
      {
        ...QuizDisplayRequest(frame).fields,
        'phase': 'quizReady',
        'triesLeft': frame.triesLeft,
        'status': 'choices',
        'choices': <Object?>[...quizCanaries],
      },
      QuizDisplayRequest(frame).fields,
      QuizReplyKind.advance,
    ) as QuizChoices;

class QuizDisplayActor extends WordDisplayActor implements QuizDisplayClient {
  int advances = 0, answers = 0, releases = 0;
  Completer<QuizDisplayReply>? heldAdvance, heldAnswer, heldRelease;
  bool holdTerminal = false;
  QuizFeedback feedback = QuizFeedback.correct;
  QuizAnswered? lastAnswer;
  QuizChoices? lastChoices;
  @override
  Future<QuizDisplayReply> retireSetupWords(WordDisplayRequest request) {
    releases++;
    if (!holdTerminal) end(WordDisplayEnd.continued);
    return heldRelease?.future ?? Future.value(const SetupWordsRetired(false));
  }

  @override
  Future<QuizDisplayReply> advanceQuiz(QuizDisplayRequest request) async {
    advances++;
    if (heldAdvance case final pending?) return pending.future;
    final old = request.frame;
    final answer = lastAnswer;
    final nextRevision = old.revision! + (answer == null ? 0 : 1);
    lastAnswer = null;
    if (answer?.triesLeft == 0 ||
        (old.round == 24 && answer?.feedback == QuizFeedback.correct)) {
      return QuizAdvanced(
        SetupFlowSnapshot(
          id: old.id,
          generation: old.generation,
          revision: nextRevision,
          phase: answer?.triesLeft == 0
              ? SetupFlowPhase.backupExhausted
              : SetupFlowPhase.backupConfirmed,
        ),
      );
    }
    final frame = SetupFlowSnapshot(
      id: old.id,
      generation: old.generation,
      revision: nextRevision,
      phase: SetupFlowPhase.quizReady,
      round: old.round! + (answer?.feedback == QuizFeedback.correct ? 1 : 0),
      triesLeft: answer?.triesLeft ?? old.triesLeft,
    );
    return lastChoices = publicQuizChoices(frame);
  }

  @override
  Future<QuizDisplayReply> chooseQuiz(
    QuizDisplayRequest request,
    int slot,
  ) async {
    answers++;
    return heldAnswer?.future ??
        (lastAnswer = QuizAnswered(
          feedback,
          request.frame.triesLeft! - (feedback == QuizFeedback.wrong ? 1 : 0),
        ));
  }
}
