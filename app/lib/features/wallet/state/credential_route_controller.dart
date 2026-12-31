import 'dart:async';

import '../../settings/state/vault_keyboard_preference.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/secret_payload.dart';
import '../../../core/native/native_client.dart';
import 'credential_form_state.dart';

enum CredentialRoutePhase { absent, active, checking, faulted }

final class _CredentialRun {
  _CredentialRun(this.operation, this.context);
  final String operation;
  final CredentialContext context;
  final terminal = Completer<CredentialResult>();
  NeedCredential? challenge;
  CredentialMethod? localMethod;
  String? biometricName;
  bool retry = false;
  CredentialFeedback feedback = CredentialFeedback.none;
  bool revoked = false, revoking = false;
  bool returningToSet = false;
}

/// Local form/operation state. No native frame, route ticket or paint ACK.
final class CredentialRouteController extends ChangeNotifier
    implements CredentialOperationRunner {
  CredentialRouteController(
    this.client, {
    this.vaultKeyboard,
    bool initiallyActive = true,
    CredentialContext Function(CredentialFlow)? contextFor,
    Duration Function()? now,
  }) : _foreground = initiallyActive,
       _contextFor = contextFor ?? CredentialContext.new,
       _now =
           now ?? (() => Duration(microseconds: _clock.elapsedMicroseconds)) {
    _biometricSubscription = client.biometricStarts.listen((event) {
      final run = _current;
      if (run == null ||
          event.operation != run.operation ||
          run.revoked ||
          run.retry ||
          _phase != CredentialRoutePhase.checking ||
          _disposed ||
          _cleanupUncertain) {
        return;
      }
      run.biometricName = event.name;
      _frame = null;
      _checkingCover = true;
      _changed();
    });
    _subscription = client.revocations.listen((event) {
      final run = _current;
      if (run?.operation == event.operation) unawaited(_revoke(run!));
    });
  }
  static final _clock = Stopwatch()..start();
  final VaultKeyboardPreference Function()? vaultKeyboard;
  final CredentialOperationClient client;
  final CredentialContext Function(CredentialFlow) _contextFor;
  final Duration Function() _now;
  late final StreamSubscription<BiometricStarted> _biometricSubscription;
  String? _retainedBiometricName;
  String? get biometricName =>
      _current?.biometricName ?? _retainedBiometricName;
  CredentialFeedback? get biometricRetry {
    final run = _current;
    return run != null &&
            run.retry &&
            !_privacyCovered &&
            !run.revoked &&
            _foreground &&
            !_cleanupUncertain &&
            !_disposed
        ? run.feedback
        : null;
  }

  late final StreamSubscription<OperationRevoked> _subscription;
  _CredentialRun? _current;
  CredentialFormState? _frame;
  VoidCallback? _retireInput;
  bool _foreground, _disposed = false, _cleanupUncertain = false;
  Duration _challengedAt = Duration.zero;
  CredentialRoutePhase _phase = CredentialRoutePhase.absent;
  int _presentationGeneration = 0;
  int _concealmentGeneration = 0;
  bool _checkingCover = false;
  bool _privacyCovered = false;

  /// Invalidates value-free submitted-count paint; it grants no input authority.
  int get concealmentGeneration => _concealmentGeneration;
  CredentialRoutePhase get phase => _phase;
  CredentialFormState? get frame => _frame;
  CredentialFlow? get activeFlow => _current?.context.flow;
  bool get showsCheckingCover =>
      _checkingCover &&
      (biometricName != null ||
          _phase == CredentialRoutePhase.checking ||
          !_foreground);
  bool get paintsCredential => _frame != null && !showsCheckingCover;
  bool get hasOpaquePresentation => paintsCredential || showsCheckingCover;

  /// Presentation and input use the same elapsed time since the native challenge.
  int get remainingDelayMs {
    final challenge = _current?.challenge;
    if (challenge == null) return 0;
    final remaining =
        challenge.remainingDelayMs - (_now() - _challengedAt).inMilliseconds;
    return remaining > 0 ? remaining : 0;
  }

  bool get inputEnabled =>
      !_disposed &&
      !_cleanupUncertain &&
      _foreground &&
      _phase == CredentialRoutePhase.active &&
      _frame != null &&
      remainingDelayMs == 0;

  @override
  Future<CredentialResult> run(
    String operation,
    CredentialFlow flow,
    Future<CredentialStep> Function() start,
  ) {
    if (_disposed ||
        _cleanupUncertain ||
        _current != null ||
        !credentialOperationId(operation)) {
      return Future.error(const CredentialFailure(CredentialFailureCode.busy));
    }
    final run = _current = _CredentialRun(operation, _contextFor(flow));
    ++_presentationGeneration;
    _retainedBiometricName = null;
    _checkingCover = false;
    _phase = CredentialRoutePhase.checking;
    _changed();
    unawaited(_observe(run, Future.sync(start), admission: true));
    return run.terminal.future;
  }

  VoidCallback registerInputRetirement(Object identity, VoidCallback retire) {
    if (!identical(_frame?.identity, identity) ||
        _disposed ||
        _cleanupUncertain) {
      retire();
      return () {};
    }
    _retireInput = retire;
    return () {
      if (identical(_retireInput, retire)) _retireInput = null;
    };
  }

  bool _clearInput() {
    final retire = _retireInput;
    _retireInput = null;
    try {
      retire?.call();
    } catch (_) {
      markInputCleanupUncertain();
    }
    return !_cleanupUncertain;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  bool _owns(_CredentialRun run) =>
      identical(_current, run) && !run.terminal.isCompleted;

  bool _legal(_CredentialRun run, NeedCredential step) =>
      switch (run.context.flow) {
        CredentialFlow.unlock => step.purpose == CredentialPurpose.unlock,
        CredentialFlow.setupCreate || CredentialFlow.setupRestore =>
          step.purpose == CredentialPurpose.set ||
              step.purpose == CredentialPurpose.confirm,
        CredentialFlow.change => const {
          CredentialPurpose.current,
          CredentialPurpose.set,
          CredentialPurpose.confirm,
        }.contains(step.purpose),
        CredentialFlow.removal => step.purpose == CredentialPurpose.delete,
        _ => step.purpose == CredentialPurpose.authorize,
      };
  void _show(
    _CredentialRun run,
    NeedCredential step, {
    CredentialMethod? method,
  }) {
    if (!_clearInput()) {
      unawaited(_revoke(run));
      return;
    }
    if (step.feedback.isBiometric) {
      run.biometricName ??= switch (step.feedback) {
        CredentialFeedback.faceIDUnavailable => 'Face ID',
        CredentialFeedback.touchIDUnavailable => 'Touch ID',
        _ => 'Biometrics',
      };
      run.retry = true;
      _frame = null;
      _checkingCover = true;
      _changed();
      return;
    }
    run.biometricName = null;
    run.retry = false;
    final inputMethod = method ?? run.localMethod ?? step.method;
    if (inputMethod == CredentialMethod.password) {
      vaultKeyboard?.call().prepareForPrompt();
    }
    final remaining = remainingDelayMs;
    _frame = CredentialFormState(
      context: run.context,
      purpose: step.purpose,
      method: inputMethod,
      remainingMs: remaining,
      feedback: remaining > 0 ? CredentialFeedback.delayed : run.feedback,
    );
    _checkingCover = false;
    _phase = CredentialRoutePhase.active;
    _changed();
  }

  Future<void> _observe(
    _CredentialRun run,
    Future<CredentialStep> pending, {
    bool admission = false,
  }) async {
    try {
      final step = await pending;
      if (!_owns(run) || step.operation != run.operation) {
        if (step is NeedCredential) step.token.dispose();
        if (_owns(run)) await _revoke(run);
        return;
      }
      switch (step) {
        case NeedCredential():
          if (run.revoked ||
              !_legal(run, step) ||
              (step.feedback.isBiometric &&
                  (step.remainingDelayMs != 0 ||
                      step.purpose == CredentialPurpose.set ||
                      step.purpose == CredentialPurpose.confirm))) {
            step.token.dispose();
            await _revoke(run);
            return;
          }
          run.challenge?.token.dispose();
          run.challenge = step;
          run.feedback = step.feedback;
          _challengedAt = _now();
          _phase = CredentialRoutePhase.active;
          if ((_foreground || step.feedback.isBiometric) && !_disposed) {
            _show(run, step);
          }
        case CredentialDone():
          _finish(run, step.result);
        case CredentialFailed():
          _fail(run, step.code);
      }
    } on NativeFailure catch (failure) {
      if (_owns(run) && admission) {
        _failWith(run, failure);
      } else if (_owns(run)) {
        await _revoke(run);
      }
    } on PlatformException catch (failure) {
      if (_owns(run) && admission) {
        _failWith(run, failure);
      } else if (_owns(run)) {
        await _revoke(run);
      }
    } catch (_) {
      // Resolve an ambiguous submission by exact cancellation/terminal read,
      // never by comparing the credential again.
      if (_owns(run)) await _revoke(run);
    }
  }

  void _finish(_CredentialRun run, CredentialResult result) {
    if (!_owns(run)) return;
    if (result.outcome == CredentialOutcome.completed &&
        const {
          CredentialFlow.unlock,
          CredentialFlow.change,
        }.contains(run.context.flow) &&
        result.selectionSession == null &&
        !(run.context.flow == CredentialFlow.unlock &&
            result.value?['status'] == 'observed' &&
            result.value?['version'] == 2 &&
            result.value?['inventory'] is Map &&
            result.value?.length == 3)) {
      _fail(run, CredentialFailureCode.invalidRequest);
      return;
    }
    _settle(run, result: result);
  }

  void _fail(_CredentialRun run, CredentialFailureCode code) =>
      _failWith(run, CredentialFailure(code));

  void _failWith(_CredentialRun run, Object failure) =>
      _settle(run, failure: failure);

  void _settle(
    _CredentialRun run, {
    CredentialResult? result,
    Object? failure,
  }) {
    if (!_owns(run)) return;
    assert((result == null) != (failure == null));
    _clearInput();
    run.challenge?.token.dispose();
    if (result != null && !_cleanupUncertain && !run.revoked && !_disposed) {
      try {
        if (run.context.accept?.call(result) == false) {
          failure = const CredentialFailure(
            CredentialFailureCode.staleOperation,
          );
        }
      } catch (_) {
        failure = const CredentialFailure(CredentialFailureCode.invalidRequest);
      }
    }
    final rewound =
        run.returningToSet &&
        _foreground &&
        result?.outcome == CredentialOutcome.cancelled &&
        result?.value?['status'] == 'rewound';
    final presentation =
        failure == null &&
            (result?.outcome == CredentialOutcome.completed || rewound) &&
            !_cleanupUncertain &&
            (!run.revoked || rewound)
        ? run.context.resultPresentation
        : null;
    final retain = presentation != null && (_frame != null || _checkingCover);
    final retainedFrame = retain ? _frame : null;
    _retainedBiometricName = retain ? run.biometricName : null;
    _current = null;
    _frame = retainedFrame;
    _checkingCover = retain && _checkingCover;
    _phase = _cleanupUncertain
        ? CredentialRoutePhase.faulted
        : retain
        ? CredentialRoutePhase.checking
        : CredentialRoutePhase.absent;
    if (_cleanupUncertain) {
      failure = const CredentialFailure(CredentialFailureCode.cleanupUncertain);
    }
    if (failure != null) {
      run.terminal.completeError(failure);
    } else {
      run.terminal.complete(result!);
    }
    _changed();
    if (retain) {
      final generation = ++_presentationGeneration;
      void release() {
        if (_disposed ||
            generation != _presentationGeneration ||
            _current != null ||
            !identical(_frame, retainedFrame)) {
          return;
        }
        _frame = null;
        _retainedBiometricName = null;
        _checkingCover = false;
        _phase = CredentialRoutePhase.absent;
        _changed();
      }

      // The purpose owns success and failure publication. This future carries
      // no credential, token, selected-session proof or rendered-frame ACK.
      unawaited(
        presentation.then((_) => release(), onError: (_, _) => release()),
      );
    }
  }

  Future<void> submit(SecretPayload payload) async {
    final run = _current;
    final step = run?.challenge;
    if (run == null ||
        step == null ||
        !inputEnabled ||
        _frame?.method != payload.method ||
        payload.hasConfirmation != (_frame?.combinedPassword ?? false)) {
      payload.dispose();
      return;
    }
    _phase = CredentialRoutePhase.checking;
    Future<CredentialStep> pending;
    try {
      pending = client.submit(
        run.operation,
        step.token,
        payload,
        commit:
            step.purpose == CredentialPurpose.set ||
            step.purpose == CredentialPurpose.confirm,
      );
    } catch (_) {
      payload.dispose();
      await _revoke(run);
      return;
    }
    if (!_clearInput()) {
      unawaited(_revoke(run));
    }
    _changed();
    await _observe(run, pending);
  }

  Future<void> retryBiometric() async {
    final run = _current;
    final step = run?.challenge;
    if (run == null || step == null || biometricRetry == null) return;
    run.retry = false;
    _phase = CredentialRoutePhase.checking;
    _changed();
    await _observe(
      run,
      Future.sync(() => client.retryBiometric(run.operation, step.token)),
    );
  }

  bool canPerform(CredentialAction action) =>
      (action == CredentialAction.cancel &&
          biometricRetry != null &&
          activeFlow != CredentialFlow.unlock) ||
      !_disposed &&
          !_cleanupUncertain &&
          _foreground &&
          _current != null &&
          (_frame?.actions.contains(action) ?? false) &&
          (action == CredentialAction.back ||
              action == CredentialAction.cancel ||
              inputEnabled);
  Future<void> perform(CredentialAction action) async {
    final run = _current;
    if (run == null || !canPerform(action)) return;
    if (action == CredentialAction.back &&
        run.context.flow == CredentialFlow.change &&
        _frame?.purpose == CredentialPurpose.confirm) {
      if (!_clearInput()) {
        await _revoke(run);
        return;
      }
      run.challenge?.token.dispose();
      run.challenge = null;
      run.localMethod = null;
      _phase = CredentialRoutePhase.checking;
      _frame = null;
      _changed();
      await _observe(run, client.changeBack(run.operation));
      return;
    }
    if (action == CredentialAction.back || action == CredentialAction.cancel) {
      await _revoke(
        run,
        returningToSet:
            action == CredentialAction.back &&
            (_frame?.isSetup ?? false) &&
            _frame?.purpose == CredentialPurpose.confirm &&
            run.context.resultPresentation != null,
      );
      return;
    }
    final step = run.challenge!;
    run.localMethod = action == CredentialAction.switchToPin
        ? CredentialMethod.pin
        : CredentialMethod.password;
    if (run.feedback != CredentialFeedback.delayed) {
      run.feedback = CredentialFeedback.none;
    }
    _show(run, step);
  }

  @override
  Future<void> revoke(String operation) async {
    final run = _current;
    if (run == null || run.operation != operation) return;
    await _revoke(run);
    await run.terminal.future;
  }

  Future<void> _revoke(
    _CredentialRun run, {
    bool returningToSet = false,
  }) async {
    if (!_owns(run) || run.revoking) return;
    run.revoked = true;
    run.revoking = true;
    _clearInput();
    run.challenge?.token.dispose();
    // Back may replace a setup Confirm child with a new Set child. The form
    // has already retired its buffers/controllers; keep only disabled empty
    // paint while native drains, then only for its actual rewind receipt.
    run.returningToSet = returningToSet && _foreground && !_cleanupUncertain;
    if (!run.returningToSet) _frame = null;
    _checkingCover = run.biometricName != null && !_cleanupUncertain;
    _phase = _cleanupUncertain
        ? CredentialRoutePhase.faulted
        : run.returningToSet || run.biometricName != null
        ? CredentialRoutePhase.checking
        : CredentialRoutePhase.absent;
    _changed();
    try {
      final step = await client.revoke(run.operation);
      if (step.operation != run.operation) {
        if (step is NeedCredential) step.token.dispose();
        _fail(run, CredentialFailureCode.cleanupUncertain);
        return;
      }
      if (step is NeedCredential) {
        step.token.dispose();
        _fail(run, CredentialFailureCode.cleanupUncertain);
      } else if (step is CredentialDone) {
        _finish(run, step.result);
      } else if (step is CredentialFailed) {
        _fail(run, step.code);
      }
    } catch (_) {
      _fail(run, CredentialFailureCode.cleanupUncertain);
    }
  }

  void setForeground(bool active) {
    if (_disposed) return;
    _foreground = active;
    if (!active) {
      ++_concealmentGeneration;
      if (_phase == CredentialRoutePhase.checking) _checkingCover = true;
      _clearInput();
      if (_phase != CredentialRoutePhase.checking) _frame = null;
    } else if (_current case final run?
        when !run.revoked &&
            _phase != CredentialRoutePhase.checking &&
            run.challenge != null) {
      _show(run, run.challenge!);
    }
    _changed();
  }

  void markInputCleanupUncertain() {
    _cleanupUncertain = true;
    _phase = CredentialRoutePhase.faulted;
    _frame = null;
    _checkingCover = false;
    final run = _current;
    scheduleMicrotask(() {
      if (run != null && _owns(run)) unawaited(_revoke(run));
      _changed();
    });
  }

  void clearForPrivacy() {
    _privacyCovered = true;
    ++_concealmentGeneration;
    if (!_clearInput()) {
      throw const CredentialFailure(CredentialFailureCode.cleanupUncertain);
    }
    if (_phase != CredentialRoutePhase.checking) _frame = null;
    _changed();
  }

  void restoreAfterPrivacy() {
    _privacyCovered = false;
    final run = _current;
    if (!_disposed &&
        _foreground &&
        !_cleanupUncertain &&
        run != null &&
        !run.revoked &&
        _phase == CredentialRoutePhase.active &&
        run.challenge != null) {
      _show(run, run.challenge!);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    final run = _current;
    if (run != null) unawaited(_revoke(run));
    _clearInput();
    _frame = null;
    _checkingCover = false;
    _disposed = true;
    unawaited(_biometricSubscription.cancel());
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
