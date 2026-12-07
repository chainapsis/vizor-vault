import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/quiz_display_contract.dart';
import '../../setup/native/recovery_client.dart';

/// Owns only this route's current choices and selected ordinal.
final class QuizDisplayController extends ChangeNotifier
    with WidgetsBindingObserver {
  QuizDisplayController({
    required this.client,
    required SetupFlowSnapshot initial,
    required this.isCurrent,
    required this.cancelNative,
    required this.onFailure,
    required this.onComplete,
    this.onPublished,
  }) : _frame = initial;
  final QuizDisplayClient client;
  final bool Function() isCurrent;
  final Future<void> Function() cancelNative;
  final Future<void> Function(NativeFailure) onFailure;
  final void Function(SetupFlowSnapshot) onComplete;
  final VoidCallback? onPublished;
  bool _hasPublished = false;
  bool get hasPublished => _hasPublished;
  SetupFlowSnapshot _frame;
  SetupFlowSnapshot get frame => _frame;
  OwnedQuizChoices? _choices;
  OwnedQuizChoices? get choices => _choices;
  int? _selected;
  int? get selected => _selected;
  QuizAnswered? _answer;
  QuizAnswered? get answer => _answer;
  bool _busy = false, _closed = false, _disposed = false, _started = false;
  bool get canChoose =>
      !_closed && !_busy && _answer == null && _choices != null;
  StreamSubscription<PrivacyCover>? _privacy;
  Timer? _feedback;
  Future<void>? _cancellation;

  Future<void> run() async {
    if (_started || _closed || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    var privacy = client.wordPrivacy;
    _privacy = client.privacyCovers.listen((next) {
      if (privacy != null && !next.supersedes(privacy!)) return;
      privacy = next;
      unawaited(close());
    });
    if (!isCurrent() ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        const {
          PrivacyState.lockUnconfirmed,
          PrivacyState.unavailable,
        }.contains(privacy?.state)) {
      await close();
      return;
    }
    await _advance();
  }

  Future<void> choose(int slot) async {
    if (!canChoose || slot < 1 || slot > 5 || !isCurrent()) return;
    _busy = true;
    _selected = slot;
    _notify();
    try {
      final reply = await client.chooseQuiz(QuizDisplayRequest(_frame), slot);
      if (_closed || !isCurrent()) return;
      if (reply is QuizDisplayRejected) throw reply.failure;
      if (reply is! QuizAnswered ||
          reply.triesLeft !=
              _frame.triesLeft! -
                  (reply.feedback == QuizFeedback.wrong ? 1 : 0)) {
        throw const NativeFailure('recovery_unavailable');
      }
      _answer = reply;
      _notify();
      // Cosmetic timing only; native has already verified and spent the attempt.
      _feedback = Timer(
        Duration(
          milliseconds: reply.feedback == QuizFeedback.correct ? 260 : 520,
        ),
        () {
          _feedback = null;
          if (!_closed) unawaited(_advance());
        },
      );
    } catch (error) {
      await _fail(error);
    }
  }

  Future<void> _advance() async {
    if (_closed || !isCurrent()) return;
    final previous = _frame;
    final answer = _answer;
    _retireChoices();
    _busy = true;
    _notify();
    bool abandoned = false;
    try {
      final pending = client.advanceQuiz(QuizDisplayRequest(previous)).then((
        reply,
      ) {
        if (abandoned || _closed || !isCurrent()) {
          if (reply is QuizChoices) reply.choices.dispose();
        }
        return reply;
      });
      final reply = await pending.timeout(
        displayAdvanceJoinLimit,
        onTimeout: () {
          abandoned = true;
          throw TimeoutException('quiz advance');
        },
      );
      if (_closed || !isCurrent()) return;
      if (reply is QuizDisplayRejected) throw reply.failure;
      final revision = previous.revision! + (answer == null ? 0 : 1);
      if (reply is QuizChoices) {
        final frame = reply.frame;
        final round =
            previous.round! +
            (answer?.feedback == QuizFeedback.correct ? 1 : 0);
        if (frame.id != previous.id ||
            frame.generation != previous.generation ||
            frame.revision != revision ||
            frame.round != round ||
            frame.triesLeft != (answer?.triesLeft ?? previous.triesLeft)) {
          reply.choices.dispose();
          throw const NativeFailure('recovery_unavailable');
        }
        _frame = frame;
        _choices = reply.choices;
        _hasPublished = true;
        _busy = false;
        _notify();
        if (identical(_choices, reply.choices) && !reply.choices.disposed) {
          onPublished?.call();
        }
      } else if (reply is QuizAdvanced &&
          answer != null &&
          reply.frame.id == previous.id &&
          reply.frame.generation == previous.generation &&
          reply.frame.revision == revision &&
          ((answer.feedback == QuizFeedback.correct &&
                  previous.round == 24 &&
                  reply.frame.phase == SetupFlowPhase.backupConfirmed) ||
              (answer.feedback == QuizFeedback.wrong &&
                  answer.triesLeft == 0 &&
                  reply.frame.phase == SetupFlowPhase.backupExhausted))) {
        retire();
        onComplete(reply.frame);
      } else {
        if (reply is QuizChoices) reply.choices.dispose();
        throw const NativeFailure('recovery_unavailable');
      }
    } catch (error) {
      abandoned = true;
      await _fail(error);
    }
  }

  void _retireChoices() {
    _choices?.dispose();
    _choices = null;
    _selected = null;
    _answer = null;
  }

  void retire() {
    _closed = true;
    _feedback?.cancel();
    _feedback = null;
    _retireChoices();
    _notify();
  }

  Future<void> _fail(Object error) async {
    if (_closed) return;
    retire();
    await onFailure(
      error is NativeFailure
          ? error
          : const NativeFailure('recovery_unavailable'),
    );
  }

  Future<void> close() {
    retire();
    return _cancellation ??= cancelNative();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(close());
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final needsCancel = _started && !_closed;
    retire();
    if (needsCancel) unawaited(close());
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_privacy?.cancel());
    super.dispose();
  }
}
