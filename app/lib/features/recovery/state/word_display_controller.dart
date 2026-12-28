import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/word_display_contract.dart';
import '../../../core/native/quiz_display_contract.dart';

/// Owns a route-local display until native purpose settlement.
final class WordDisplayController extends ChangeNotifier
    with WidgetsBindingObserver {
  WordDisplayController(
    this.client,
    this.request, {
    required this.cancelNative,
    required this.isCurrent,
    this.beforeFailureCleanup,
    this.onPublished,
  });
  final WordDisplayClient client;
  final WordDisplayRequest request;
  final Future<void> Function() cancelNative;
  final bool Function() isCurrent;
  final void Function(NativeFailure)? beforeFailureCleanup;
  final VoidCallback? onPublished;
  OwnedWordDisplay? _words;
  OwnedWordDisplay? get words => _words;
  bool _hasPublished = false;
  bool get hasPublished => _hasPublished;
  Future<WordDisplayReply>? _terminalExchange;
  final _terminal = Completer<WordDisplayTerminal>();
  StreamSubscription<PrivacyCover>? _privacy;
  Future<void>? _closing;
  bool _started = false, _retired = false, _disposed = false, _handoff = false;
  bool _suspended = false;
  bool get suspended => _suspended;

  Future<WordDisplayTerminal> run() async {
    if (_started || _disposed) throw const NativeFailure('phrase_unavailable');
    _started = true;
    _terminal.future.ignore();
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
        _concealForTransient();
      }
    });
    try {
      if (const {
        PrivacyState.lockUnconfirmed,
        PrivacyState.unavailable,
      }.contains(client.wordPrivacy?.state)) {
        throw const WordDisplayTerminationFailure('vault_storage', true);
      }
      if (!isCurrent()) {
        throw const NativeFailure('vault_phrase_interrupted');
      }
      // Register first, without awaiting the parked reply or serializing sends.
      final terminalExchange = _terminalExchange = client.awaitWordTerminal(
        request,
      );
      unawaited(
        terminalExchange.then(
          _end,
          onError: (Object _) {
            _recordFailure(const NativeFailure('phrase_unavailable'));
            if (!_terminal.isCompleted) {
              _terminal.completeError(
                const NativeFailure('phrase_unavailable'),
              );
            }
            retire();
            unawaited(close());
          },
        ),
      );
      if (WidgetsBinding.instance.lifecycleState != null &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.inactive) {
          _concealForTransient();
        } else {
          await close();
        }
        return await _settledTerminal();
      }
      final reply = await client.consumeWords(request);
      if (reply is OwnedWordDisplay) {
        if (_suspended) {
          reply.dispose();
        } else if (_retired ||
            _disposed ||
            !isCurrent() ||
            (WidgetsBinding.instance.lifecycleState != null &&
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.resumed)) {
          reply.dispose();
          await close();
        } else {
          _words = reply;
          _hasPublished = true;
          _notify();
          if (identical(_words, reply) && !reply.disposed) {
            onPublished?.call();
          }
        }
      } else if (request.setup &&
          reply is WordDisplayFailure &&
          reply.code == WordDisplayFailureCode.inactive) {
        _concealForTransient();
      } else {
        _end(reply);
      }
      return await _settledTerminal();
    } catch (error) {
      retire();
      _recordFailure(error);
      try {
        await _cancel();
      } catch (_) {
        if (error is NativeFailure &&
            (error is WordDisplayTerminationFailure ||
                error.code == 'vault_recovery_screenshot_exposure')) {
          throw WordDisplayTerminationFailure(error.code, true);
        }
        throw const WordDisplayTerminationFailure('vault_storage', true);
      }
      if (error is NativeFailure) rethrow;
      throw const NativeFailure('phrase_unavailable');
    } finally {
      retire();
      WidgetsBinding.instance.removeObserver(this);
      await _privacy?.cancel();
    }
  }

  Future<WordDisplayTerminal> _settledTerminal() async {
    final terminal = await _terminal.future;
    if (terminal.reason == WordDisplayEnd.suspended) {
      final observed = await _terminalExchange!.timeout(
        displayAdvanceJoinLimit,
      );
      if (observed is WordDisplayFailure) throw observed.failure;
      if (observed is WordDisplayTerminal && observed.failure != null) {
        throw observed.failure!;
      }
      if (observed is! WordDisplayTerminal ||
          observed.uncertain ||
          observed.reason != WordDisplayEnd.suspended) {
        throw const WordDisplayTerminationFailure('vault_storage', true);
      }
    }
    if (terminal.failure case final failure?) throw failure;
    return terminal;
  }

  void _end(WordDisplayReply reply) {
    if (request.setup &&
        reply is WordDisplayTerminal &&
        reply.reason == WordDisplayEnd.suspended &&
        !reply.uncertain) {
      _suspended = true;
    }
    retire();
    if (_terminal.isCompleted) return;
    switch (reply) {
      case WordDisplayTerminal():
        if (reply.failure case final failure?) _recordFailure(failure);
        _terminal.complete(reply);
      case WordDisplayFailure():
        _recordFailure(reply.failure);
        _terminal.completeError(reply.failure);
      case OwnedWordDisplay():
        reply.dispose();
        _recordFailure(const NativeFailure('phrase_unavailable'));
        _terminal.completeError(const NativeFailure('phrase_unavailable'));
    }
  }

  void _recordFailure(Object error) => beforeFailureCleanup?.call(
    error is NativeFailure ? error : const NativeFailure('phrase_unavailable'),
  );

  /// Removes owned references before navigation, Q handoff or native cleanup.
  void retire() {
    _retired = true;
    _words?.dispose();
    _words = null;
    _notify();
  }

  void beginContinuation() {
    _handoff = true;
    retire();
  }

  void _concealForTransient() {
    _suspended = true;
    retire();
  }

  /// Joins the real transport Futures, not the synthetic route terminal.
  Future<void> releaseForQuiz(QuizDisplayClient quiz) async {
    final pending = _terminalExchange;
    if (!request.setup ||
        pending == null ||
        _handoff ||
        _retired ||
        _disposed) {
      throw const NativeFailure('recovery_unavailable');
    }
    beginContinuation();
    final replies = await Future.wait<Object>([
      quiz.retireSetupWords(request),
      pending,
    ]).timeout(displayAdvanceJoinLimit);
    final retired = replies[0];
    final terminal = replies[1];
    if (terminal is WordDisplayTerminal &&
        !terminal.uncertain &&
        terminal.reason == WordDisplayEnd.suspended &&
        (retired is SetupWordsRetired && !retired.uncertain ||
            retired is QuizDisplayRejected &&
                const {
                  WordDisplayFailureCode.staleRead,
                  WordDisplayFailureCode.inactive,
                }.contains(retired.code))) {
      throw const SetupDisplaySuspended();
    }
    if (retired is QuizDisplayRejected) throw retired.failure;
    if (retired is! SetupWordsRetired ||
        retired.uncertain ||
        terminal is! WordDisplayTerminal ||
        terminal.uncertain ||
        terminal.reason != WordDisplayEnd.continued) {
      if (terminal is WordDisplayTerminal && terminal.failure != null) {
        throw terminal.failure!;
      }
      throw const WordDisplayTerminationFailure('vault_storage', true);
    }
    if (_suspended) throw const SetupDisplaySuspended();
  }

  Future<void> _cancel() {
    if (_closing case final pending?) return pending;
    final done = Completer<void>();
    _closing = done.future;
    Future.sync(cancelNative).then(done.complete, onError: done.completeError);
    return done.future;
  }

  Future<void> close() async {
    retire();
    try {
      await _cancel();
    } catch (_) {
      if (!_terminal.isCompleted) {
        _terminal.completeError(
          const WordDisplayTerminationFailure('vault_storage', true),
        );
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      _concealForTransient();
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
    retire();
    if (_started && !_handoff && !_terminal.isCompleted) unawaited(close());
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_privacy?.cancel());
    super.dispose();
  }
}
