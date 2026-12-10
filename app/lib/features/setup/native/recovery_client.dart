import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
import '../model/setup_lock_options.dart';

enum RecoveryMode { create, restore }

enum RecoveryProfile {
  androidStrongBox('android-strongbox'),
  androidTee('android-tee'),
  iosKeychain('ios-keychain-device-passcode');

  const RecoveryProfile(this.wireId);
  final String wireId;
}

enum RecoveryOutcome {
  completed,
  cancelled,
  cancelledAfterBackupExhaustion,
  capacityReached,
}

enum SetupFlowPhase {
  lockChoice,
  nativeFlow,
  restoreInput,
  backupIntroduction,
  wordsReady,
  quizReady,
  backupExhausted,
  backupConfirmed,
  saving,
  completed,
  cancelled,
  cancelledAfterBackupExhaustion,
  failed,
  absent;

  bool get terminal => switch (this) {
    completed || cancelled || cancelledAfterBackupExhaustion || failed => true,
    _ => false,
  };
}

enum SetupQuizEnd {
  cancelled,
  interrupted,
  capture,
  exposure,
  expired,
  unavailable,
}

enum SetupBiometricNotice { none, later }

enum SetupBackupAction {
  revealWords(SetupFlowPhase.backupIntroduction),
  showWordsAgain(SetupFlowPhase.backupExhausted),
  beginQuiz(SetupFlowPhase.wordsReady),
  save(SetupFlowPhase.backupConfirmed);

  const SetupBackupAction(this.phase);
  final SetupFlowPhase phase;
}

const setupFailureCodes = {
  'invalid_argument',
  'vault_inactive',
  'vault_busy',
  'vault_expired',
  'vault_denied',
  'vault_unavailable',
  'vault_already_exists',
  'vault_missing',
  'vault_corrupt',
  'vault_storage',
  'vault_native',
  'vault_not_empty',
  'vault_wallet_full',
  'vault_recovery_interrupted',
  'vault_screen_capture_active',
  'vault_screenshot_taken',
  'vault_recovery_screenshot_exposure',
};

/// Public presentation receipt. It carries no native custody authority.
final class SetupFlowSnapshot {
  const SetupFlowSnapshot({
    required this.id,
    required this.generation,
    required this.phase,
    this.revision,
    this.method,
    this.useBiometrics,
    this.biometricName,
    this.biometricAvailability,
    this.biometricNotice,
    this.code,
    this.round,
    this.triesLeft,
    this.quizEnd,
    this.quizCleanupUncertain,
  });

  final String id;
  final int generation;
  final int? revision;
  final SetupFlowPhase phase;
  final SetupCredentialMethod? method;
  final bool? useBiometrics;
  final String? biometricName;
  final SetupBiometricAvailability? biometricAvailability;
  final SetupBiometricNotice? biometricNotice;
  final String? code;
  final int? round, triesLeft;
  final SetupQuizEnd? quizEnd;
  final bool? quizCleanupUncertain;

  static SetupFlowSnapshot parse(Object? value, String id, {int? generation}) {
    Never invalid() => throw const NativeFailure('invalid_recovery_result');
    if (value is! Map ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        !isPrivateOperationId(id) ||
        !_positiveInteger(value['generation']) ||
        (generation != null && value['generation'] != generation)) {
      invalid();
    }
    final phase = SetupFlowPhase.values
        .where((p) => p.name == value['phase'])
        .firstOrNull;
    if (phase == null) invalid();
    final keys = <String>{'version', 'id', 'generation', 'phase'};
    if (phase != SetupFlowPhase.absent) {
      keys.add('revision');
      if (!_positiveInteger(value['revision'])) invalid();
    }
    SetupCredentialMethod? method;
    SetupBiometricAvailability? availability;
    SetupBiometricNotice? notice;
    if (phase == SetupFlowPhase.lockChoice) {
      keys.addAll({
        'method',
        'useBiometrics',
        'biometricName',
        'biometricAvailability',
      });
      method = SetupCredentialMethod.values
          .where((m) => m.name == value['method'])
          .firstOrNull;
      availability = SetupBiometricAvailability.values
          .where((a) => a.name == value['biometricAvailability'])
          .firstOrNull;
      if (method == null ||
          availability == null ||
          value['useBiometrics'] is! bool ||
          !const {
            'Face ID',
            'Touch ID',
            'Optic ID',
            'Fingerprint',
            'Biometrics',
          }.contains(value['biometricName']) ||
          (value['useBiometrics'] == true &&
              availability != SetupBiometricAvailability.available)) {
        invalid();
      }
    } else if (phase == SetupFlowPhase.backupIntroduction) {
      keys.add('biometricNotice');
      notice = SetupBiometricNotice.values
          .where((n) => n.name == value['biometricNotice'])
          .firstOrNull;
      if (notice == null) invalid();
    } else if (phase == SetupFlowPhase.quizReady) {
      keys.addAll({'round', 'triesLeft'});
      if (value['round'] is! int ||
          (value['round'] as int) < 1 ||
          (value['round'] as int) > 24 ||
          value['triesLeft'] is! int ||
          (value['triesLeft'] as int) < 1 ||
          (value['triesLeft'] as int) > 3) {
        invalid();
      }
    } else if (phase == SetupFlowPhase.failed) {
      keys.add('code');
      if (!setupFailureCodes.contains(value['code'])) invalid();
    }
    SetupQuizEnd? quizEnd;
    bool? quizCleanupUncertain;
    if (value.containsKey('quizEnd') || value.containsKey('cleanup')) {
      keys.addAll({'quizEnd', 'cleanup'});
      quizEnd = SetupQuizEnd.values
          .where((e) => e.name == value['quizEnd'])
          .firstOrNull;
      if (!const {
            SetupFlowPhase.failed,
            SetupFlowPhase.cancelled,
          }.contains(phase) ||
          quizEnd == null ||
          !const {'settled', 'uncertain'}.contains(value['cleanup'])) {
        invalid();
      }
      if (phase == SetupFlowPhase.failed &&
          ((quizEnd == SetupQuizEnd.capture &&
                  value['code'] != 'vault_screen_capture_active') ||
              (quizEnd == SetupQuizEnd.exposure &&
                  value['code'] != 'vault_recovery_screenshot_exposure'))) {
        invalid();
      }
      quizCleanupUncertain = value['cleanup'] == 'uncertain';
    }
    if (value.length != keys.length || !value.keys.every(keys.contains)) {
      invalid();
    }
    return SetupFlowSnapshot(
      id: id,
      generation: value['generation'] as int,
      revision: value['revision'] as int?,
      phase: phase,
      method: method,
      useBiometrics: value['useBiometrics'] as bool?,
      biometricName: value['biometricName'] as String?,
      biometricAvailability: availability,
      biometricNotice: notice,
      code: value['code'] as String?,
      round: value['round'] as int?,
      triesLeft: value['triesLeft'] as int?,
      quizEnd: quizEnd,
      quizCleanupUncertain: quizCleanupUncertain,
    );
  }
}

bool _positiveInteger(Object? value) =>
    value is int && value > 0 && value <= 0x7fffffffffffffff;

abstract interface class RecoveryClient {
  Future<SetupFlowSnapshot> begin(
    String id,
    RecoveryMode mode,
    RecoveryProfile profile,
  );
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot frame,
    SetupCredentialMethod method,
    bool useBiometrics,
  );
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot frame,
    SetupBackupAction action,
  );
  Future<SetupFlowSnapshot> resumeDisplay(SetupFlowSnapshot suspended);
  Future<SetupFlowSnapshot> awaitCompletion(SetupFlowSnapshot saving);
  Future<SetupFlowSnapshot> awaitTermination(SetupFlowSnapshot owner);
  Future<SetupFlowSnapshot> read(SetupFlowSnapshot owner);
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot owner);
}

/// The bounded native setup seam; no credential, words or native token crosses it.
class PlatformRecoveryClient implements RecoveryClient {
  PlatformRecoveryClient({this.credentialOperations});
  final CredentialOperationRunner? credentialOperations;
  ({String parent, int generation, String operation})? _child;

  Future<void> _joinChild(SetupFlowSnapshot terminal) async {
    if (!terminal.phase.terminal && terminal.phase != SetupFlowPhase.absent) {
      return;
    }
    final child = _child;
    if (child == null ||
        child.parent != terminal.id ||
        child.generation != terminal.generation) {
      return;
    }
    try {
      await credentialOperations!.revoke(child.operation);
    } catch (_) {
      throw const NativeFailure('vault_storage');
    }
  }

  RecoveryMode? _mode;
  CredentialFlow get _credentialFlow => _mode == RecoveryMode.restore
      ? CredentialFlow.setupRestore
      : CredentialFlow.setupCreate;
  static const _channel = PlatformCapabilityClient.channel;

  Map<String, Object> _owner(SetupFlowSnapshot frame) => {
    'version': 1,
    'id': frame.id,
    'generation': frame.generation,
  };

  Future<Object?> _invoke(String command, Map<String, Object> arguments) =>
      _withSetupFailures(
        () => _channel.invokeMethod<Object?>(command, arguments),
      );

  Future<T> _withSetupFailures<T>(Future<T> Function() invoke) async {
    try {
      return await invoke();
    } on PlatformException catch (error) {
      throw NativeFailure(
        setupFailureCodes.contains(error.code)
            ? error.code
            : 'recovery_unavailable',
      );
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NativeFailure('recovery_unavailable');
    }
  }

  @override
  Future<SetupFlowSnapshot> begin(
    String id,
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_argument');
    }
    _mode = mode;
    final frame = SetupFlowSnapshot.parse(
      await _invoke('beginSetupFlow', {
        'version': 1,
        'id': id,
        'mode': mode.name,
        'profile': profile.wireId,
      }),
      id,
    );
    if (frame.phase != SetupFlowPhase.lockChoice || frame.revision != 1) {
      throw const NativeFailure('invalid_recovery_result');
    }
    return frame;
  }

  Future<Map<String, dynamic>?> _credentialAdvance(
    SetupFlowSnapshot frame,
    Map<String, Object> choices,
  ) => _withSetupFailures(() async {
    String? operation;
    try {
      var revision = frame.revision!;
      while (true) {
        final receipt = await runCredentialOperation(
          credentialOperations,
          _credentialFlow,
          'continueSetupFlow',
          {..._owner(frame), 'revision': revision, ...choices},
          onOperation: (id) {
            operation = id;
            _child = (
              parent: frame.id,
              generation: frame.generation,
              operation: id,
            );
          },
        );
        final value = credentialPurposeValue(receipt);
        if (const {
              'restoreInput',
              'wordsReady',
              'quizReady',
              'backupConfirmed',
              'backupExhausted',
            }.contains(value?['phase']) &&
            receipt.outcome != CredentialOutcome.completed) {
          throw const NativeFailure('invalid_recovery_result');
        }
        if (value == null || value['status'] != 'rewound') return value;
        final nextRevision = value['revision'];
        if (receipt.outcome != CredentialOutcome.cancelled ||
            value.length != 5 ||
            value['version'] is! int ||
            value['version'] != 1 ||
            value['id'] != frame.id ||
            value['generation'] is! int ||
            value['generation'] != frame.generation ||
            nextRevision is! int ||
            nextRevision <= revision ||
            nextRevision > 0x7fffffffffffffff) {
          throw const NativeFailure('invalid_recovery_result');
        }
        revision = nextRevision;
      }
    } finally {
      if (_child?.operation == operation) _child = null;
    }
  });

  @override
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot frame,
    SetupCredentialMethod method,
    bool useBiometrics,
  ) async {
    final result = SetupFlowSnapshot.parse(
      await _credentialAdvance(frame, {
        'method': method.name,
        'useBiometrics': useBiometrics,
      }),
      frame.id,
      generation: frame.generation,
    );
    if (result.revision == null ||
        result.revision! < frame.revision! + 2 ||
        !(result.phase.terminal ||
            result.phase == SetupFlowPhase.lockChoice ||
            result.phase == SetupFlowPhase.restoreInput ||
            result.phase == SetupFlowPhase.backupIntroduction)) {
      throw const NativeFailure('invalid_recovery_result');
    }
    return result;
  }

  @override
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot frame,
    SetupBackupAction action,
  ) async {
    if (frame.phase != action.phase) {
      throw const NativeFailure('invalid_argument');
    }
    final result = SetupFlowSnapshot.parse(
      await _credentialAdvance(frame, {'action': action.name}),
      frame.id,
      generation: frame.generation,
    );
    final validPhase =
        result.phase.terminal ||
        switch (action) {
          SetupBackupAction.save => result.phase == SetupFlowPhase.saving,
          SetupBackupAction.revealWords || SetupBackupAction.showWordsAgain =>
            result.phase == SetupFlowPhase.wordsReady,
          SetupBackupAction.beginQuiz =>
            result.phase == SetupFlowPhase.quizReady,
        };
    final minimumRevision = frame.revision! + 1;
    if (!validPhase ||
        result.revision == null ||
        result.revision! < minimumRevision ||
        (result.phase == SetupFlowPhase.saving &&
            result.revision != frame.revision! + 1)) {
      throw const NativeFailure('invalid_recovery_result');
    }
    return result;
  }

  @override
  Future<SetupFlowSnapshot> resumeDisplay(SetupFlowSnapshot suspended) async {
    if (!const {
      SetupFlowPhase.wordsReady,
      SetupFlowPhase.quizReady,
    }.contains(suspended.phase)) {
      throw const NativeFailure('invalid_argument');
    }
    final next = SetupFlowSnapshot.parse(
      await _credentialAdvance(suspended, {'action': 'resumeDisplay'}),
      suspended.id,
      generation: suspended.generation,
    );
    final phaseAllowed =
        next.phase.terminal ||
        next.phase == suspended.phase ||
        (suspended.phase == SetupFlowPhase.quizReady &&
            const {
              SetupFlowPhase.backupConfirmed,
              SetupFlowPhase.backupExhausted,
            }.contains(next.phase));
    if (!phaseAllowed ||
        next.revision == null ||
        next.revision! <= suspended.revision! ||
        (next.phase == SetupFlowPhase.quizReady &&
            (next.round! < suspended.round! ||
                next.round! > suspended.round! + 1 ||
                next.triesLeft! > suspended.triesLeft!))) {
      throw const NativeFailure('invalid_recovery_result');
    }
    return next;
  }

  @override
  Future<SetupFlowSnapshot> awaitCompletion(SetupFlowSnapshot saving) async {
    if (saving.phase != SetupFlowPhase.saving) {
      throw const NativeFailure('invalid_argument');
    }
    final result = SetupFlowSnapshot.parse(
      await _invoke('awaitSetupCompletion', {
        ..._owner(saving),
        'revision': saving.revision!,
      }),
      saving.id,
      generation: saving.generation,
    );
    if (result.phase != SetupFlowPhase.absent &&
        (!result.phase.terminal || result.revision! <= saving.revision!)) {
      throw const NativeFailure('invalid_recovery_result');
    }
    await _joinChild(result);
    return result;
  }

  @override
  Future<SetupFlowSnapshot> awaitTermination(SetupFlowSnapshot owner) async {
    final result = SetupFlowSnapshot.parse(
      await _invoke('awaitSetupTermination', _owner(owner)),
      owner.id,
      generation: owner.generation,
    );
    if (!result.phase.terminal || result.revision! <= owner.revision!) {
      throw const NativeFailure('invalid_recovery_result');
    }
    await _joinChild(result);
    return result;
  }

  Future<SetupFlowSnapshot> _observe(
    String command,
    SetupFlowSnapshot owner,
  ) async {
    final result = SetupFlowSnapshot.parse(
      await _invoke(command, _owner(owner)),
      owner.id,
      generation: owner.generation,
    );
    if (result.revision != null && result.revision! < owner.revision!) {
      throw const NativeFailure('invalid_recovery_result');
    }
    await _joinChild(result);
    return result;
  }

  @override
  Future<SetupFlowSnapshot> read(SetupFlowSnapshot owner) async {
    final frame = await _observe('readSetupFlow', owner);
    if (const {
      SetupFlowPhase.backupConfirmed,
      SetupFlowPhase.backupExhausted,
    }.contains(frame.phase)) {
      throw const NativeFailure('invalid_recovery_result');
    }
    return frame;
  }

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot owner) async {
    final result = await _observe('cancelSetupFlow', owner);
    if (!result.phase.terminal && result.phase != SetupFlowPhase.absent) {
      throw const NativeFailure('invalid_recovery_result');
    }
    return result;
  }
}
