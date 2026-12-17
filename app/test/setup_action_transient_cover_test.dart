import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_flow_controller_test.dart' show nextMicrotasks;

/// Scripted public setup actions; every reply is completed by the test.
final class ScriptedSetupClient implements RecoveryClient {
  int generation = 0, cancellations = 0;
  final terminations = <int, Completer<SetupFlowSnapshot>>{};
  final replies = <Completer<SetupFlowSnapshot>>[];
  final actions = <Object>[];
  SetupFlowSnapshot? owner;

  SetupFlowSnapshot frame(SetupFlowPhase phase, int revision) =>
      SetupFlowSnapshot(
        id: owner!.id,
        generation: owner!.generation,
        revision: revision,
        phase: phase,
        method: phase == SetupFlowPhase.lockChoice
            ? SetupCredentialMethod.pin
            : null,
        useBiometrics: phase == SetupFlowPhase.lockChoice ? false : null,
        biometricName: phase == SetupFlowPhase.lockChoice ? 'Face ID' : null,
        biometricAvailability: phase == SetupFlowPhase.lockChoice
            ? SetupBiometricAvailability.available
            : null,
      );

  Future<SetupFlowSnapshot> _next(Object action) {
    actions.add(action);
    final reply = Completer<SetupFlowSnapshot>();
    replies.add(reply);
    return reply.future;
  }

  @override
  Future<SetupFlowSnapshot> begin(
    String id,
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async {
    owner = SetupFlowSnapshot(
      id: id,
      generation: ++generation,
      revision: 1,
      phase: SetupFlowPhase.lockChoice,
      method: SetupCredentialMethod.pin,
      useBiometrics: false,
      biometricName: 'Face ID',
      biometricAvailability: SetupBiometricAvailability.available,
    );
    return owner!;
  }

  @override
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot frame,
    SetupCredentialMethod method,
    bool useBiometrics,
  ) => _next('lock');

  @override
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot frame,
    SetupBackupAction action,
  ) => _next(action);

  @override
  Future<SetupFlowSnapshot> resumeDisplay(SetupFlowSnapshot suspended) =>
      throw StateError('Not part of this fixture');

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot owner) async {
    cancellations++;
    return frame(SetupFlowPhase.cancelled, 99);
  }

  @override
  Future<SetupFlowSnapshot> awaitCompletion(SetupFlowSnapshot saving) =>
      Completer<SetupFlowSnapshot>().future;

  @override
  Future<SetupFlowSnapshot> read(SetupFlowSnapshot owner) async => owner;

  @override
  Future<SetupFlowSnapshot> awaitTermination(SetupFlowSnapshot owner) =>
      terminations
          .putIfAbsent(owner.generation, Completer<SetupFlowSnapshot>.new)
          .future;
}

Future<(SetupFlowController, ScriptedSetupClient, Future<RecoveryOutcome>)>
_createFlow() async {
  final native = ScriptedSetupClient();
  final flow = SetupFlowController(native);
  final result = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
  result.ignore();
  await nextMicrotasks();
  return (flow, native, result);
}

Future<void> _reach(
  SetupFlowController flow,
  ScriptedSetupClient native,
  SetupFlowPhase phase,
) async {
  final pending = flow.continueFlow();
  await nextMicrotasks();
  native.replies.last.complete(native.frame(phase, 3));
  await pending;
  expect(flow.publicFrame?.phase, phase);
}

const _inactive = NativeFailure('vault_inactive');

void main() {
  test(
    'cover refusal of lock-method Continue pauses on the same choice',
    () async {
      final (flow, native, _) = await _createFlow();
      addTearDown(flow.dispose);
      final frame = flow.publicFrame;
      final pending = flow.continueFlow();
      await nextMicrotasks();
      native.replies.single.completeError(_inactive);
      await pending;
      await nextMicrotasks();
      expect(flow.active, isTrue, reason: 'Setup must not be cancelled');
      expect(native.cancellations, 0);
      expect(flow.publicFrame, same(frame));
      expect(flow.nativeCovered, isFalse);
      expect(flow.canContinue, isTrue);

      // A fresh tap after the cover lifts continues the same parent.
      final retry = flow.continueFlow();
      await nextMicrotasks();
      native.replies.last.complete(
        native.frame(SetupFlowPhase.backupIntroduction, 3),
      );
      await retry;
      expect(flow.publicFrame?.phase, SetupFlowPhase.backupIntroduction);
      expect(native.actions, ['lock', 'lock']);
    },
  );

  for (final action in [
    SetupBackupAction.revealWords,
    SetupBackupAction.showWordsAgain,
    SetupBackupAction.save,
  ]) {
    test(
      'cover refusal of ${action.name} pauses on ${action.phase.name}',
      () async {
        final (flow, native, _) = await _createFlow();
        addTearDown(flow.dispose);
        await _reach(flow, native, action.phase);
        final frame = flow.publicFrame;
        final pending = flow.continueBackup(action);
        await nextMicrotasks();
        native.replies.last.completeError(_inactive);
        await pending;
        await nextMicrotasks();
        expect(flow.active, isTrue, reason: 'Setup must not be cancelled');
        expect(native.cancellations, 0);
        expect(flow.publicFrame, same(frame));
        expect(flow.saving, isFalse);
        expect(flow.nativeCovered, isFalse);
        expect(flow.canActOnBackup, isTrue);

        final retry = flow.continueBackup(action);
        await nextMicrotasks();
        expect(native.actions.where((a) => a == action), hasLength(2));
        native.replies.last.complete(
          native.frame(
            action == SetupBackupAction.save
                ? SetupFlowPhase.saving
                : SetupFlowPhase.wordsReady,
            4,
          ),
        );
        await retry;
        expect(flow.publicFrame?.revision, 4);
      },
    );
  }

  test('a paused action still ends on the native terminal receipt', () async {
    final (flow, native, result) = await _createFlow();
    addTearDown(flow.dispose);
    await _reach(flow, native, SetupFlowPhase.backupConfirmed);
    final pending = flow.continueBackup(SetupBackupAction.save);
    await nextMicrotasks();
    native.replies.last.completeError(_inactive);
    await pending;
    native.terminations[native.owner!.generation]!.complete(
      SetupFlowSnapshot(
        id: native.owner!.id,
        generation: native.owner!.generation,
        revision: 5,
        phase: SetupFlowPhase.failed,
        code: 'vault_recovery_interrupted',
      ),
    );
    await expectLater(
      result,
      throwsA(
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'vault_recovery_interrupted',
        ),
      ),
    );
    expect(flow.active, isFalse);
  });

  test('a busy refusal still fails setup', () async {
    final (flow, native, result) = await _createFlow();
    addTearDown(flow.dispose);
    final pending = flow.continueFlow();
    await nextMicrotasks();
    native.replies.single.completeError(const NativeFailure('vault_busy'));
    await pending;
    await expectLater(result, throwsA(isA<NativeFailure>()));
    expect(native.cancellations, 1);
  });
}
