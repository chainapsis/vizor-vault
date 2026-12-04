import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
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
  bool get active => _terminal != null;
  Future<RecoveryOutcome>? get result => _terminal?.future;
  bool _nativeCovered = false;
  bool get nativeCovered => active && _nativeCovered;
  bool _acknowledged = false;
  SetupFlowSnapshot? _acknowledgingFrame;
  bool _cancelRequested = false;
  bool _saveRequested = false;
  bool get saving => active && _saveRequested;
  Future<void>? _cancellation;
  bool _disposed = false;
  RecoveryMode? _mode;
  bool cleanupUncertain = false;
  SetupCredentialMethod method = SetupCredentialMethod.pin;
  bool useBiometrics = false;

  bool get canContinue => canEdit && _acknowledged;
  bool get canEdit =>
      _publicFrame?.phase == SetupFlowPhase.lockChoice && !_cancelRequested;
  bool get canGoBack =>
      !saving &&
      _publicFrame != null &&
      _publicFrame!.phase != SetupFlowPhase.saving &&
      !_cancelRequested;
  bool get canActOnBackup =>
      canGoBack &&
      _acknowledged &&
      _publicFrame!.phase != SetupFlowPhase.lockChoice;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<RecoveryOutcome> run(
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async {
    if (active || _disposed || cleanupUncertain) {
      throw const NativeFailure('vault_busy');
    }
    final terminal = Completer<RecoveryOutcome>();
    // Attach the error listener before a synchronous native result can settle it.
    final result = terminal.future;
    result.ignore();
    _terminal = terminal;
    _mode = mode;
    _owner = null;
    _publicFrame = null;
    _cancelRequested = false;
    _saveRequested = false;
    _cancellation = null;
    _acknowledgingFrame = null;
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

  Future<void> acknowledgeFrame(SetupFlowSnapshot frame) async {
    if (!identical(_publicFrame, frame) ||
        _acknowledged ||
        identical(_acknowledgingFrame, frame) ||
        _cancelRequested) {
      return;
    }
    _acknowledgingFrame = frame;
    try {
      await _client.acknowledgeFrame(frame);
      if (identical(_publicFrame, frame) && !_cancelRequested) {
        _acknowledged = true;
        _notify();
      }
    } catch (error) {
      // A saving ACK is presentation only. Its lost deadline cannot cancel or
      // restart accepted persistence; the single waiter owns the true terminal.
      if (identical(_publicFrame, frame) &&
          frame.phase != SetupFlowPhase.saving) {
        await _failAfterCleanup(error);
      }
    } finally {
      if (identical(_acknowledgingFrame, frame)) _acknowledgingFrame = null;
    }
  }

  Future<void> continueFlow() async {
    if (!canContinue) return;
    final frame = _publicFrame!;
    final selectedMethod = method;
    final selectedBiometrics = useBiometrics;
    await _continue(
      () => _client.continueFlow(frame, selectedMethod, selectedBiometrics),
    );
  }

  Future<void> continueBackup(SetupBackupAction action) async {
    if (!canActOnBackup || _publicFrame!.phase != action.phase) return;
    final frame = _publicFrame!;
    // Block user navigation from the Save tap, including the accepted-reply
    // handoff. Real lifecycle cancellation still joins the native operation.
    if (action == SetupBackupAction.save) _saveRequested = true;
    await _continue(() => _client.continueBackup(frame, action));
  }

  Future<void> _continue(Future<SetupFlowSnapshot> Function() invoke) async {
    final terminal = _terminal;
    _publicFrame = null;
    _nativeCovered = true;
    _acknowledged = false;
    _notify();
    try {
      final next = await invoke();
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (_cancelRequested && !next.phase.terminal) {
        await _cancelOwner();
      } else {
        _accept(next);
      }
    } catch (error) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        await _failAfterCleanup(error);
      }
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
    _cancelRequested = true;
    _publicFrame = null;
    _nativeCovered = true;
    _notify();
    if (_owner != null) await _cancelOwner();
    try {
      await terminal.future;
    } catch (_) {
      // The run owner publishes the fixed failure and blocks uncertain cleanup.
    }
  }

  Future<void> _cancelOwner() => _cancellation ??= () async {
    final terminal = _terminal;
    final owner = _owner!;
    try {
      final result = await _client.cancel(owner);
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (!result.phase.terminal) throw const NativeFailure('vault_storage');
      _accept(result);
    } catch (_) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        cleanupUncertain = true;
        _fail(const NativeFailure('vault_storage'));
      }
    }
  }();

  Future<void> _failAfterCleanup(Object error) async {
    final terminal = _terminal;
    final failure = error is NativeFailure
        ? error
        : const NativeFailure('recovery_unavailable');
    _cancelRequested = true;
    _publicFrame = null;
    _nativeCovered = true;
    _notify();
    try {
      final result = await _client.cancel(_owner!);
      if (!identical(_terminal, terminal) || terminal!.isCompleted) return;
      if (!result.phase.terminal) throw const NativeFailure('vault_storage');
      if (result.phase == SetupFlowPhase.completed ||
          result.phase == SetupFlowPhase.failed) {
        _accept(result);
      } else {
        _fail(failure);
      }
    } catch (_) {
      if (identical(_terminal, terminal) && !terminal!.isCompleted) {
        cleanupUncertain = true;
        _fail(const NativeFailure('vault_storage'));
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
          SetupFlowPhase.backupExhausted,
          SetupFlowPhase.backupConfirmed,
          SetupFlowPhase.saving,
        }.contains(frame.phase)) {
      unawaited(
        _failAfterCleanup(const NativeFailure('invalid_recovery_result')),
      );
      return;
    }
    _owner = frame;
    switch (frame.phase) {
      case SetupFlowPhase.lockChoice:
        _publicFrame = frame;
        _nativeCovered = false;
        _acknowledged = false;
        method = frame.method!;
        useBiometrics = frame.useBiometrics!;
        _notify();
      case SetupFlowPhase.backupIntroduction:
      case SetupFlowPhase.backupExhausted:
      case SetupFlowPhase.backupConfirmed:
      case SetupFlowPhase.saving:
        _publicFrame = frame;
        _nativeCovered = false;
        _acknowledged = false;
        _notify();
        if (frame.phase == SetupFlowPhase.saving) {
          unawaited(_awaitCompletion(frame));
        }
      case SetupFlowPhase.completed:
        terminal.complete(RecoveryOutcome.completed);
      case SetupFlowPhase.cancelled:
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

  @override
  void dispose() {
    _disposed = true;
    unawaited(cancel());
    super.dispose();
  }
}
