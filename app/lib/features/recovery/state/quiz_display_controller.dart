import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/quiz_display_contract.dart';
import '../../setup/native/recovery_client.dart';

/// Owns this route's choices and wrong picks for the current word position.
final class QuizDisplayController extends ChangeNotifier
    with WidgetsBindingObserver {
  QuizDisplayController({
    required this.client,
    required SetupFlowSnapshot initial,
    required this.isCurrent,
    required this.cancelNative,
    required this.onFailure,
    required this.onComplete,
    this.onSuspended,
    this.onPublished,
  }) : _frame = initial;
  final QuizDisplayClient client;
  final bool Function() isCurrent;
  final Future<void> Function() cancelNative;
  final Future<void> Function(NativeFailure) onFailure;
  final void Function(SetupFlowSnapshot) onComplete;
  final Future<void> Function(SetupFlowSnapshot)? onSuspended;
  final VoidCallback? onPublished;
  bool _hasPublished = false;
  bool get hasPublished => _hasPublished;
  SetupFlowSnapshot _frame;
  SetupFlowSnapshot get frame => _frame;
  OwnedQuizChoices? _choices;
  OwnedQuizChoices? get choices => _choices;
  final _wrongPicks = <String>{};
  bool get hasWrongPicks => _wrongPicks.isNotEmpty;
  bool isWrongPick(int slot) {
    final choices = _choices;
    return choices != null &&
        !choices.disposed &&
        slot >= 1 &&
        slot <= 5 &&
        _wrongPicks.contains(choices.word(slot - 1));
  }

  int? _selected;
  int? get selected => _selected;
  QuizAnswered? _answer;
  QuizAnswered? get answer => _answer;
  bool _busy = false, _closed = false, _disposed = false, _started = false;
  bool _suspended = false;
  Completer<void>? _exchange;
  bool get canChoose =>
      !_closed && !_suspended && !_busy && _answer == null && _choices != null;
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
      if (const {
        PrivacyState.lockUnconfirmed,
        PrivacyState.unavailable,
      }.contains(next.state)) {
        unawaited(close());
      } else {
        _suspend();
      }
    });
    if (!isCurrent() ||
        const {
          PrivacyState.lockUnconfirmed,
          PrivacyState.unavailable,
        }.contains(privacy?.state)) {
      await close();
      return;
    }
    if (WidgetsBinding.instance.lifecycleState != null &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      if (WidgetsBinding.instance.lifecycleState ==
          AppLifecycleState.inactive) {
        _suspend();
      } else {
        await close();
      }
      return;
    }
    await _advance();
  }

  Future<void> choose(int slot) async {
    if (!canChoose ||
        slot < 1 ||
        slot > 5 ||
        isWrongPick(slot) ||
        !isCurrent()) {
      return;
    }
    _busy = true;
    _selected = slot;
    _notify();
    final exchange = _exchange = Completer<void>();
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
      if (reply.feedback == QuizFeedback.wrong) {
        // Read only the still-visible owner; a covered in-flight reply may
        // spend an attempt, but must not retain words after concealment.
        if (!_suspended && _choices?.disposed == false) {
          _wrongPicks.add(_choices!.word(slot - 1));
        }
        _selected = null;
      }
      _answer = reply;
      _notify();
      if (_suspended) return;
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
      if (error is NativeFailure && error.code == 'vault_phrase_interrupted') {
        _suspend();
      } else {
        await _fail(error);
      }
    } finally {
      if (identical(_exchange, exchange)) _exchange = null;
      exchange.complete();
    }
  }

  Future<void> _advance() async {
    if (_closed || _suspended || !isCurrent()) return;
    final previous = _frame;
    final answer = _answer;
    // A wrong answer keeps this position visible until its reshuffled payload
    // (or exhausted result) arrives. Other transitions retire the old words.
    if (answer?.feedback != QuizFeedback.wrong) _retireChoices();
    _busy = true;
    _notify();
    bool abandoned = false;
    final exchange = _exchange = Completer<void>();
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
      final revision = previous.revision! + (answer == null ? 0 : 2);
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
        if (_suspended) {
          reply.choices.dispose();
          return;
        }
        if (frame.round != previous.round) _wrongPicks.clear();
        final oldChoices = _choices;
        _choices = reply.choices;
        _selected = null;
        _answer = null;
        oldChoices?.dispose();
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
      if (error is NativeFailure && error.code == 'vault_phrase_interrupted') {
        _suspend();
      } else {
        await _fail(error);
      }
    } finally {
      if (identical(_exchange, exchange)) _exchange = null;
      exchange.complete();
    }
  }

  void _retireChoices() {
    _wrongPicks.clear();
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

  void _suspend() {
    if (_closed || _suspended) return;
    _suspended = true;
    _feedback?.cancel();
    _feedback = null;
    _choices?.dispose();
    _choices = null;
    _selected = null;
    _wrongPicks.clear();
    _notify();
    unawaited(_drainSuspension());
  }

  Future<void> _drainSuspension() async {
    while (_exchange != null) {
      final pending = _exchange!;
      await pending.future;
    }
    if (_closed || !isCurrent()) return;
    final current = _frame;
    retire();
    await onSuspended?.call(current);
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
    if (state == AppLifecycleState.inactive) {
      _suspend();
    } else if (state != AppLifecycleState.resumed) {
      unawaited(close());
    }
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
