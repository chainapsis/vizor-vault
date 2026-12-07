import '../../features/setup/native/recovery_client.dart';
import 'credential_operation_contract.dart';
import 'native_client.dart';
import 'word_display_contract.dart';

const displayAdvanceJoinLimit = Duration(seconds: 5);

enum QuizFeedback { correct, wrong }

/// Public correlation only; the native create draft retains all authority.
final class QuizDisplayRequest {
  const QuizDisplayRequest(this.frame);
  final SetupFlowSnapshot frame;
  bool get valid =>
      credentialOperationId(frame.id) &&
      _positive(frame.generation) &&
      _positive(frame.revision) &&
      frame.phase == SetupFlowPhase.quizReady &&
      _range(frame.round, 1, 24) &&
      _range(frame.triesLeft, 1, 3);
  Map<String, Object> get fields => {
    'version': 1,
    'id': frame.id,
    'generation': frame.generation,
    'revision': frame.revision!,
    'round': frame.round!,
  };
}

bool _positive(Object? value) =>
    value is int && value > 0 && value <= 0x7fffffffffffffff;
bool _range(Object? value, int min, int max) =>
    value is int && value >= min && value <= max;

enum QuizReplyKind { retireWords, advance, answer }

sealed class QuizDisplayReply {
  const QuizDisplayReply();

  static QuizDisplayReply parse(
    Object? value,
    Map<String, Object> request,
    QuizReplyKind kind,
  ) {
    List? choices;
    Never invalid() => throw const NativeFailure('recovery_unavailable');
    try {
      if (value is! Map) invalid();
      choices = value['choices'] is List ? value['choices'] as List : null;
      // Advance may increase only the revision. The controller checks the
      // exact outstanding round/budget progression before adopting the owner.
      for (final entry in request.entries) {
        if (kind == QuizReplyKind.advance &&
            const {'revision', 'round'}.contains(entry.key) &&
            value['status'] != 'failed') {
          continue;
        }
        if ((entry.value is int
                ? value[entry.key] is! int
                : value[entry.key] is! String) ||
            value[entry.key] != entry.value) {
          invalid();
        }
      }
      final base = request.keys.toSet();
      final status = value['status'];
      if (status == 'failed' &&
          credentialKeys(value, {...base, 'status', 'code'})) {
        final code = WordDisplayFailureCode.values
            .where((code) => code.name == value['code'])
            .firstOrNull;
        if (code != null) return QuizDisplayRejected(code);
        invalid();
      }
      if (kind == QuizReplyKind.retireWords &&
          status == 'retired' &&
          credentialKeys(value, {...base, 'status', 'cleanup'}) &&
          const {'settled', 'uncertain'}.contains(value['cleanup'])) {
        return SetupWordsRetired(value['cleanup'] == 'uncertain');
      }
      if (kind == QuizReplyKind.answer &&
          status == 'answered' &&
          credentialKeys(value, {...base, 'status', 'feedback', 'triesLeft'})) {
        final feedback = QuizFeedback.values
            .where((f) => f.name == value['feedback'])
            .firstOrNull;
        if (feedback == null ||
            !_range(value['triesLeft'], 0, 3) ||
            (feedback == QuizFeedback.wrong && value['triesLeft'] == 3)) {
          invalid();
        }
        return QuizAnswered(feedback, value['triesLeft'] as int);
      }
      if (kind == QuizReplyKind.advance) {
        final fields = Map<Object?, Object?>.of(value)
          ..remove('status')
          ..remove('choices')
          ..remove('cleanup');
        late SetupFlowSnapshot frame;
        try {
          frame = SetupFlowSnapshot.parse(
            fields,
            request['id'] as String,
            generation: request['generation'] as int,
          );
        } finally {
          fields.clear();
        }
        if (status == 'choices' &&
            frame.phase == SetupFlowPhase.quizReady &&
            credentialKeys(value, {
              'version',
              'id',
              'generation',
              'revision',
              'phase',
              'round',
              'triesLeft',
              'status',
              'choices',
            }) &&
            choices?.length == 5 &&
            choices!.every(
              (w) => w is String && RegExp(r'^[a-z]{1,8}$').hasMatch(w),
            ) &&
            choices.toSet().length == 5) {
          return QuizChoices(
            frame,
            OwnedQuizChoices._(
              List<String?>.generate(5, (i) => choices![i] as String),
            ),
          );
        }
        if (status == 'advanced' &&
            const {
              SetupFlowPhase.backupConfirmed,
              SetupFlowPhase.backupExhausted,
            }.contains(frame.phase) &&
            credentialKeys(value, {
              'version',
              'id',
              'generation',
              'revision',
              'phase',
              'status',
              'cleanup',
            }) &&
            value['cleanup'] == 'settled') {
          return QuizAdvanced(frame);
        }
      }
      invalid();
    } finally {
      choices?.fillRange(0, choices.length, null);
      if (value is Map) value.clear();
    }
  }
}

final class SetupWordsRetired extends QuizDisplayReply {
  const SetupWordsRetired(this.uncertain);
  final bool uncertain;
}

final class QuizDisplayRejected extends QuizDisplayReply {
  const QuizDisplayRejected(this.code);
  final WordDisplayFailureCode code;
  NativeFailure get failure => WordDisplayFailure(code).failure;
}

final class QuizChoices extends QuizDisplayReply {
  const QuizChoices(this.frame, this.choices);
  final SetupFlowSnapshot frame;
  final OwnedQuizChoices choices;
}

/// Mutable references can be retired; immutable String/layout copies cannot.
final class OwnedQuizChoices {
  OwnedQuizChoices._(this._words);
  final List<String?> _words;
  bool get disposed => _words.isEmpty;
  String word(int position) => disposed ? '' : _words[position]!;
  void dispose() {
    _words.fillRange(0, _words.length, null);
    _words.clear();
  }
}

final class QuizAnswered extends QuizDisplayReply {
  const QuizAnswered(this.feedback, this.triesLeft);
  final QuizFeedback feedback;
  final int triesLeft;
}

final class QuizAdvanced extends QuizDisplayReply {
  const QuizAdvanced(this.frame);
  final SetupFlowSnapshot frame;
}

abstract interface class QuizDisplayClient implements WordDisplayClient {
  Future<QuizDisplayReply> retireSetupWords(WordDisplayRequest request);
  Future<QuizDisplayReply> advanceQuiz(QuizDisplayRequest request);
  Future<QuizDisplayReply> chooseQuiz(QuizDisplayRequest request, int slot);
}
