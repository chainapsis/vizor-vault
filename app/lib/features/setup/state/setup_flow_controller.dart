import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/word_display_contract.dart';
import '../model/setup_lock_options.dart';
import '../native/recovery_client.dart';

/// Public presentation inside one native-owned setup and backup operation.
final class SetupFlowController extends ChangeNotifier {
  SetupFlowController(this._client);

  final RecoveryClient _client;
  Completer<RecoveryOutcome>? _terminal;
  SetupFlowSnapshot? _owner;
  SetupFlowSnapshot? _publicFrame;
  SetupFlowSnapshot? get publicFrame => _publicFrame;
  SetupFlowSnapshot? _lastPublicFrame;
  SetupFlowSnapshot? _resumedDisplayFrame;
  SetupFlowSnapshot? get lastPublicFrame => _lastPublicFrame;
  Completer<void>? _resultPresentation;
  Future<void>? get resultPresentation => _resultPresentation?.future;

  /// Completes local public readiness, never a native display acknowledgment.
  void resultPresented() {
    final presentation = _resultPresentation;
    _resultPresentation = null;
    if (presentation != null && !presentation.isCompleted) {
      presentation.complete();
    }
  }

  void wordsPublished(SetupFlowSnapshot frame) {
    if (identical(_publicFrame, frame) && ownsWordDisplay(frame)) {
      resultPresented();
    }
  }

  void quizPublished(SetupFlowSnapshot frame) {
    if (identical(_publicFrame, frame) && ownsQuiz(frame)) {
      resultPresented();
    }
  }

  /// Claim once, after the matching resumed display is painted in a safe view.
  bool takeResumedDisplayAnnouncement(SetupFlowSnapshot frame) {
    if (!identical(_resumedDisplayFrame, frame) ||
        !(ownsWordDisplay(frame) || ownsQuiz(frame))) {
      return false;
    }
    _resumedDisplayFrame = null;
    return true;
  }

  bool get active => _terminal != null;
  bool get cancelling => active && _cancelRequested;
  SetupFlowPhase? _cancellationSource;
  SetupFlowPhase? get cancellationSource => _cancellationSource;
  Future<RecoveryOutcome>? get result => _terminal?.future;
  bool _nativeCovered = false;
  bool _advancing = false;
  Completer<void>? _advanceSettled;
  SetupFlowPhase _wordPreparationPhase = SetupFlowPhase.backupIntroduction;
  SetupFlowPhase get wordPreparationPhase => _wordPreparationPhase;
  bool get nativeCovered => active && _nativeCovered;
  bool _cancelRequested = false;
  bool _saveRequested = false;
  bool get saving => active && _saveRequested;
  Future<void>? _cancellation;
  Future<SetupFlowSnapshot>? _cancellationReceipt;
  bool _disposed = false;
  RecoveryMode? _mode;
  bool cleanupUncertain = false;
  bool offersPinShuffle = false;
  bool? shuffleChoice;

  void selectShuffle(bool value) {
    if (!canEdit) return;
    shuffleChoice = value;
    _notify();
  }

  SetupCredentialMethod method = SetupCredentialMethod.pin;
  bool useBiometrics = false;
  NativeFailure? _wordFailure;

  bool get canContinue => canEdit;
  bool get canEdit =>
      !_advancing &&
      _publicFrame?.phase == SetupFlowPhase.lockChoice &&
      !_cancelRequested;
  bool get canGoBack =>
      !saving &&
      !_advancing &&
      _publicFrame != null &&
      _publicFrame!.phase != SetupFlowPhase.saving &&
      !_cancelRequested;
  bool get canActOnBackup =>
      canGoBack &&
      !const {
        SetupFlowPhase.lockChoice,
        SetupFlowPhase.restoreInput,
      }.contains(_publicFrame!.phase);

  bool ownsRestoreInput(SetupFlowSnapshot frame) =>
      active &&
      !_terminal!.isCompleted &&
      !_cancelRequested &&
      _mode == RecoveryMode.restore &&
      identical(_publicFrame, frame) &&
      frame.phase == SetupFlowPhase.restoreInput;

  bool beginRestoreSubmission(SetupFlowSnapshot frame) {
    if (!ownsRestoreInput(frame) || saving) return false;
    _saveRequested = true;
    _notify();
    return true;
  }

  void rejectRestoreSubmission(SetupFlowSnapshot frame) {
    if (!ownsRestoreInput(frame)) return;
    _saveRequested = false;
    _notify();
  }

  Future<void> failRestoreInput(
    SetupFlowSnapshot frame,
    NativeFailure failure,
  ) async {
    if (ownsRestoreInput(frame)) await _failAfterCleanup(failure);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<RecoveryOutcome> run(
    RecoveryMode mode,
    RecoveryProfile profile, {
    bool firstSetup = false,
  }) async {
    if (active || _disposed || cleanupUncertain) {
      throw const NativeFailure('vault_busy');
    }
    final terminal = Completer<RecoveryOutcome>();
    // Attach the error listener before a synchronous native result can settle it.
    final result = terminal.future;
    result.ignore();
    _terminal = terminal;
    _mode = mode;
    offersPinShuffle = firstSetup && mode == RecoveryMode.create;
    shuffleChoice = null;
    _resumedDisplayFrame = null;
    _wordFailure = null;
    _advancing = false;
    _wordPreparationPhase = SetupFlowPhase.backupIntroduction;
    _owner = null;
    _publicFrame = null;
    _lastPublicFrame = null;
    resultPresented();
    _cancelRequested = false;
    _cancellationSource = null;
    _saveRequested = false;
    _cancellation = null;
    _cancellationReceipt = null;
    _nativeCovered = true;
    _notify();
    try {
      try {
        final frame = await _client.begin(
          newPrivateOperationId(),
          mode,
          profile,
        );
        _owner = frame;
        if (!frame.phase.terminal) unawaited(_awaitTermination(frame));
        if (_cancelRequested) {
          await _cancelOwner();
        } else {
          _accept(frame);
        }
      } on NativeFailure catch (failure) {
        if (failure.code == 'vault_wallet_full') {
          if (!terminal.isCompleted) {
            terminal.complete(RecoveryOutcome.capacityReached);
          }
        } else {
          if (!setupFailureCodes.contains(failure.code)) {
            cleanupUncertain = true;
          }
          _fail(failure);
        }
      } catch (_) {
        cleanupUncertain = true;
        _fail(const NativeFailure('vault_storage'));
      }
      return await result;
    } finally {
      if (identical(_terminal, terminal)) {
        _terminal = null;
        _owner = null;
        _publicFrame = null;
        _resumedDisplayFrame = null;
        _nativeCovered = false;
        _notify();
      }
    }
  }

  void selectMethod(SetupCredentialMethod value) {
    if (!canEdit) return;
    method = value;
    _notify();
  }

  void selectBiometrics(bool value) {
    if (!canEdit ||
        _publicFrame!.biometricAvailability !=
            SetupBiometricAvailability.available) {
      return;
    }
    useBiometrics = value;
    _notify();
  }

  Future<void> continueFlow() async {
    if (!canContinue) return;
    final frame = _publicFrame!;
    final selectedMethod = method;
    final selectedBiometrics = useBiometrics;
    await _continue(
      () => _pauseUnderCover(
        () => _client.continueFlow(frame, selectedMethod, selectedBiometrics),
      ),
    );
  }

  /// Native refuses a public action that races transient OS cover with
  /// `vault_inactive` before changing the parent. Keep the same frame; the
  /// action needs a fresh tap after return. Actual background, Lock and
  /// capture still end setup through the native terminal receipt.
  static Future<SetupFlowSnapshot> _pauseUnderCover(
    Future<SetupFlowSnapshot> Function() invoke,
  ) async {
    try {
      return await invoke();
    } on NativeFailure catch (failure) {
      if (failure.code != 'vault_inactive') rethrow;
      throw const _SetupActionPaused();
    }
  }

  Future<void> continueBackup(SetupBackupAction action) async {
    if (action == SetupBackupAction.beginQuiz ||
        !canActOnBackup ||
        _publicFrame!.phase != action.phase) {
      return;
    }
    final frame = _publicFrame!;
    // Block user navigation from the Save tap, including the accepted-reply
    // handoff. Real lifecycle cancellation still joins the native operation.
    if (action == SetupBackupAction.save) _saveRequested = true;
    if (action == SetupBackupAction.revealWords ||
        action == SetupBackupAction.showWordsAgain) {
      _wordPreparationPhase = frame.phase;
    }
    await _continue(
      () => _pauseUnderCover(() => _client.continueBackup(frame, action)),
    );
  }

  /// The sole beginQuiz caller: no native admission before both W exchanges wipe.
  /// Returns whether a clean suspension left W on its original parent.
  Future<bool> startQuiz(
    SetupFlowSnapshot frame,
    Future<void> Function() releaseWords,
  ) async {
    if (!ownsWordDisplay(frame) || !identical(_publicFrame, frame)) {
      return false;
    }
    var suspended = false;
    await _continue(() async {
      try {
        await releaseWords();
        if (_cancelRequested || !ownsWordDisplay(frame)) {
          throw const NativeFailure('vault_recovery_interrupted');
        }
        return await _client.continueBackup(frame, SetupBackupAction.beginQuiz);
      } on SetupDisplaySuspended {
        suspended = true;
        rethrow;
      } on NativeFailure catch (failure) {
        if (failure.code != 'vault_inactive') rethrow;
        suspended = true;
        throw const SetupDisplaySuspended();
      }
    });
    return suspended;
  }

  bool ownsQuiz(SetupFlowSnapshot initial) =>
      active &&
      !_terminal!.isCompleted &&
      _owner?.phase == SetupFlowPhase.quizReady &&
      _owner?.id == initial.id &&
      _owner?.generation == initial.generation &&
      _owner?.revision == initial.revision &&
      !_cancelRequested;

  /// Native replaces only its suspended display; the setup parent stays exact.
  Future<bool> resumeDisplay(
    SetupFlowSnapshot initial, {
    SetupFlowSnapshot? current,
  }) async {
    while (_advancing) {
      await _advanceSettled!.future;
    }
    if (!(ownsWordDisplay(initial) || ownsQuiz(initial))) return true;
    final latest = current ?? initial;
    if (latest.id != initial.id ||
        latest.generation != initial.generation ||
        latest.phase != initial.phase ||
        latest.revision == null ||
        latest.revision! < initial.revision!) {
      await _failAfterCleanup(const NativeFailure('invalid_recovery_result'));
      return true;
    }
    var inactive = false;
    await _continue(() async {
      try {
        return await _client.resumeDisplay(latest);
      } on NativeFailure catch (failure) {
        if (failure.code != 'vault_inactive') rethrow;
        inactive = true;
        throw const SetupDisplaySuspended();
      }
    }, resumingDisplay: true);
    return !inactive;
  }

  /// Only the awaited terminal advance exchange may supply the post-Q frame.
  void completeQuiz(SetupFlowSnapshot initial, SetupFlowSnapshot terminal) {
    if (!ownsQuiz(initial)) return;
    if (terminal.id != initial.id ||
        terminal.generation != initial.generation ||
        terminal.revision == null ||
        terminal.revision! <= initial.revision! ||
        !const {
          SetupFlowPhase.backupConfirmed,
          SetupFlowPhase.backupExhausted,
        }.contains(terminal.phase)) {
      unawaited(
        failQuiz(initial, const NativeFailure('invalid_recovery_result')),
      );
      return;
    }
    _accept(terminal);
  }

  Future<void> failQuiz(
    SetupFlowSnapshot initial,
    NativeFailure failure,
  ) async {
    if (ownsQuiz(initial)) {
      _wordFailure ??= failure;
      await _failAfterCleanup(failure);
    }
  }

  Future<void> _continue(
    Future<SetupFlowSnapshot> Function() invoke, {
    bool resumingDisplay = false,
  }) async {
    if (_advancing) return;
    final settled = _advanceSettled = Completer<void>();
    final terminal = _terminal;
    resultPresented();
    _resultPresentation = Completer<void>();
    _advancing = true;
    _nativeCovered = true;
    _notify();
    try {
      final next = await invoke();
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (_cancelRequested && !next.phase.terminal) {
        await _cancelOwner();
      } else {
        _resumedDisplayFrame = resumingDisplay ? next : null;
        _accept(next);
      }
    } catch (error) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        if (error is SetupDisplaySuspended) {
          _nativeCovered = false;
        } else if (error is _SetupActionPaused) {
          _nativeCovered = false;
          _saveRequested = false;
        } else {
          await _failAfterCleanup(error);
        }
      }
    } finally {
      if (identical(_terminal, terminal)) {
        _advancing = false;
        _notify();
      }
      if (identical(_terminal, terminal) &&
          !terminal!.isCompleted &&
          _publicFrame != null &&
          !const {
            SetupFlowPhase.wordsReady,
            SetupFlowPhase.quizReady,
          }.contains(_publicFrame!.phase)) {
        resultPresented();
      }
      if (identical(_advanceSettled, settled)) _advanceSettled = null;
      settled.complete();
    }
  }

  Future<void> _awaitTermination(SetupFlowSnapshot owner) async {
    final terminal = _terminal;
    try {
      final receipt = await _client.awaitTermination(owner);
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (!receipt.phase.terminal) throw const NativeFailure('vault_storage');
      _accept(receipt);
    } catch (error) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        await _failAfterCleanup(error);
      }
    }
  }

  Future<void> _awaitCompletion(SetupFlowSnapshot saving) async {
    final terminal = _terminal;
    try {
      final receipt = await _client.awaitCompletion(saving);
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (!receipt.phase.terminal) throw const NativeFailure('vault_storage');
      _accept(receipt);
    } catch (error) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        await _failAfterCleanup(error);
      }
    }
  }

  Future<void> cancel() async {
    final terminal = _terminal;
    if (terminal == null) return;
    _concealForCancellation();
    if (_owner != null) await _cancelOwner();
    try {
      await terminal.future;
    } catch (_) {
      // The run owner publishes the fixed failure and blocks uncertain cleanup.
    }
  }

  void _concealForCancellation() {
    if (_cancelRequested) return;
    _cancellationSource = _publicFrame?.phase ?? _owner?.phase;
    _cancelRequested = true;
    _publicFrame = null;
    _nativeCovered = true;
    _notify();
  }

  Future<SetupFlowSnapshot> _cancelReceipt() =>
      _cancellationReceipt ??= _client.cancel(_owner!);

  Future<void> _cancelOwner() => _cancellation ??= () async {
    final terminal = _terminal;
    try {
      final result = await _cancelReceipt();
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (!result.phase.terminal) throw const NativeFailure('vault_storage');
      _accept(result);
    } catch (_) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        cleanupUncertain = true;
        // Cleanup uncertainty keeps its fence without replacing W's cause.
        _fail(_wordFailure ?? const NativeFailure('vault_storage'));
      }
    }
  }();

  Future<void> _failAfterCleanup(Object error) async {
    final terminal = _terminal;
    final failure = error is NativeFailure
        ? error
        : const NativeFailure('recovery_unavailable');
    if (error is WordDisplayTerminationFailure && error.cleanupUncertain) {
      cleanupUncertain = true;
    }
    _concealForCancellation();
    try {
      final result = await _cancelReceipt();
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (!result.phase.terminal) throw const NativeFailure('vault_storage');
      if (result.phase == SetupFlowPhase.completed ||
          result.phase == SetupFlowPhase.failed ||
          result.quizEnd != null) {
        _accept(result);
      } else {
        _fail(failure);
      }
    } catch (_) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        cleanupUncertain = true;
        _fail(_wordFailure ?? const NativeFailure('vault_storage'));
      }
    }
  }

  void _accept(SetupFlowSnapshot frame) {
    final terminal = _terminal;
    if (terminal == null || terminal.isCompleted) return;
    final owner = _owner;
    if (owner != null &&
        (frame.id != owner.id ||
            frame.generation != owner.generation ||
            frame.revision == null ||
            frame.revision! < owner.revision!)) {
      cleanupUncertain = true;
      _fail(const NativeFailure('vault_storage'));
      return;
    }
    if (_mode != RecoveryMode.create &&
        const {
          SetupFlowPhase.backupIntroduction,
          SetupFlowPhase.wordsReady,
          SetupFlowPhase.quizReady,
          SetupFlowPhase.backupExhausted,
          SetupFlowPhase.backupConfirmed,
          SetupFlowPhase.saving,
        }.contains(frame.phase)) {
      unawaited(
        _failAfterCleanup(const NativeFailure('invalid_recovery_result')),
      );
      return;
    }
    if (_mode != RecoveryMode.restore &&
        frame.phase == SetupFlowPhase.restoreInput) {
      unawaited(
        _failAfterCleanup(const NativeFailure('invalid_recovery_result')),
      );
      return;
    }
    if (frame.quizCleanupUncertain == true) cleanupUncertain = true;
    _owner = frame;
    if (const {
      SetupFlowPhase.lockChoice,
      SetupFlowPhase.backupIntroduction,
      SetupFlowPhase.backupExhausted,
      SetupFlowPhase.backupConfirmed,
      SetupFlowPhase.saving,
    }.contains(frame.phase)) {
      _lastPublicFrame = frame;
    }
    final quizCause = switch (frame.quizEnd) {
      SetupQuizEnd.capture => 'vault_screen_capture_active',
      SetupQuizEnd.exposure => 'vault_recovery_screenshot_exposure',
      SetupQuizEnd.expired => 'vault_expired',
      SetupQuizEnd.interrupted => 'vault_recovery_interrupted',
      SetupQuizEnd.unavailable => 'vault_unavailable',
      SetupQuizEnd.cancelled || null => null,
    };
    if (quizCause != null &&
        (_wordFailure?.code != 'vault_recovery_screenshot_exposure' ||
            quizCause == 'vault_recovery_screenshot_exposure')) {
      _wordFailure = NativeFailure(quizCause);
    }
    final wordFailure = _wordFailure;
    if (wordFailure != null &&
        frame.phase.terminal &&
        frame.phase != SetupFlowPhase.completed &&
        (frame.phase != SetupFlowPhase.failed ||
            frame.code == 'vault_storage' ||
            wordFailure.code == 'vault_recovery_screenshot_exposure')) {
      if (frame.code == 'vault_storage') cleanupUncertain = true;
      _fail(wordFailure);
      return;
    }
    switch (frame.phase) {
      case SetupFlowPhase.lockChoice:
        _publicFrame = frame;
        _nativeCovered = false;
        method = frame.method!;
        useBiometrics = frame.useBiometrics!;
        _notify();
      case SetupFlowPhase.backupIntroduction:
      case SetupFlowPhase.restoreInput:
      case SetupFlowPhase.wordsReady:
      case SetupFlowPhase.quizReady:
      case SetupFlowPhase.backupExhausted:
      case SetupFlowPhase.backupConfirmed:
      case SetupFlowPhase.saving:
        _publicFrame = frame;
        _nativeCovered = false;
        _notify();
        if (frame.phase == SetupFlowPhase.saving) {
          unawaited(_awaitCompletion(frame));
        }
      case SetupFlowPhase.completed:
        terminal.complete(RecoveryOutcome.completed);
      case SetupFlowPhase.cancelled:
        if (frame.quizCleanupUncertain == true) {
          _fail(const NativeFailure('vault_storage'));
          return;
        }
        terminal.complete(RecoveryOutcome.cancelled);
      case SetupFlowPhase.cancelledAfterBackupExhaustion:
        terminal.complete(RecoveryOutcome.cancelledAfterBackupExhaustion);
      case SetupFlowPhase.failed:
        if (frame.code == 'vault_wallet_full') {
          terminal.complete(RecoveryOutcome.capacityReached);
          return;
        }
        if (frame.code == 'vault_storage') cleanupUncertain = true;
        _fail(NativeFailure(frame.code!));
      case SetupFlowPhase.nativeFlow:
      case SetupFlowPhase.absent:
        cleanupUncertain = true;
        _fail(const NativeFailure('vault_storage'));
    }
  }

  void _fail(NativeFailure failure) {
    final terminal = _terminal;
    if (terminal != null && !terminal.isCompleted) {
      terminal.completeError(failure);
    }
  }

  bool ownsWordDisplay(SetupFlowSnapshot frame) =>
      active &&
      !_terminal!.isCompleted &&
      _owner?.id == frame.id &&
      _owner?.generation == frame.generation &&
      _owner?.revision == frame.revision &&
      _owner?.phase == SetupFlowPhase.wordsReady;

  Future<void> cancelWordDisplay(SetupFlowSnapshot frame) async {
    if (ownsWordDisplay(frame)) await cancel();
  }

  void recordWordDisplayFailure(
    SetupFlowSnapshot frame,
    NativeFailure failure,
  ) {
    if (!ownsWordDisplay(frame)) return;
    if (failure.code == 'vault_storage' ||
        (failure is WordDisplayTerminationFailure &&
            failure.cleanupUncertain)) {
      cleanupUncertain = true;
    }
    if (_wordFailure == null ||
        failure.code == 'vault_recovery_screenshot_exposure') {
      _wordFailure = failure.code == 'phrase_unavailable'
          ? const NativeFailure('recovery_unavailable')
          : failure;
    }
  }

  Future<void> failWordDisplay(
    SetupFlowSnapshot frame,
    NativeFailure failure,
  ) async {
    if (ownsWordDisplay(frame)) await _failAfterCleanup(failure);
  }

  @override
  void dispose() {
    _disposed = true;
    resultPresented();
    unawaited(cancel());
    super.dispose();
  }
}

final class _SetupActionPaused implements Exception {
  const _SetupActionPaused();
}
