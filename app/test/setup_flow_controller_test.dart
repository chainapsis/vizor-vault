import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

final class ControlledSetupClient implements RecoveryClient {
  int generation = 0;
  int continues = 0;
  int cancellations = 0;
  int terminationWaits = 0;
  final terminations = <int, Completer<SetupFlowSnapshot>>{};
  final acks = <SetupFlowSnapshot>[];
  Completer<SetupFlowSnapshot>? beginReply, continueReply, cancelReply;
  SetupFlowSnapshot? owner;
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
    return beginReply?.future ?? owner!;
  }

  SetupFlowSnapshot receipt(SetupFlowPhase phase, {int revision = 3}) =>
      SetupFlowSnapshot(
        id: owner!.id,
        generation: owner!.generation,
        revision: revision,
        phase: phase,
        method: phase == SetupFlowPhase.lockChoice
            ? SetupCredentialMethod.password
            : null,
        useBiometrics: phase == SetupFlowPhase.lockChoice ? true : null,
        biometricName: phase == SetupFlowPhase.lockChoice ? 'Face ID' : null,
        biometricAvailability: phase == SetupFlowPhase.lockChoice
            ? SetupBiometricAvailability.available
            : null,
      );
  @override
  Future<void> acknowledgeFrame(SetupFlowSnapshot frame) async {
    acks.add(frame);
  }

  @override
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot frame,
    SetupCredentialMethod method,
    bool useBiometrics,
  ) async {
    continues++;
    return continueReply?.future ?? receipt(SetupFlowPhase.completed);
  }

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot owner) async {
    cancellations++;
    return cancelReply?.future ?? receipt(SetupFlowPhase.cancelled);
  }

  @override
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot frame,
    SetupBackupAction action,
  ) async =>
      throw StateError('Unexpected public backup action in this fixture');

  @override
  Future<SetupFlowSnapshot> awaitCompletion(SetupFlowSnapshot saving) async =>
      throw StateError('Unexpected saving wait in this fixture');

  @override
  Future<SetupFlowSnapshot> read(SetupFlowSnapshot owner) async => owner;

  @override
  Future<SetupFlowSnapshot> awaitTermination(SetupFlowSnapshot owner) {
    terminationWaits++;
    return terminations
        .putIfAbsent(owner.generation, Completer<SetupFlowSnapshot>.new)
        .future;
  }
}

Future<void> nextMicrotasks() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.value();
  }
}

void main() {
  test(
    'idle acknowledged Lock receives exact native termination without Continue',
    () async {
      final native = ControlledSetupClient();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      Object? failure;
      final running = flow.run(
        RecoveryMode.create,
        RecoveryProfile.iosKeychain,
      );
      unawaited(
        running.then<void>(
          (_) {},
          onError: (Object error) {
            failure = error;
          },
        ),
      );
      await nextMicrotasks();
      await flow.acknowledgeFrame(flow.publicFrame!);
      final owner = native.owner!;
      final terminal = SetupFlowSnapshot(
        id: owner.id,
        generation: owner.generation,
        revision: 2,
        phase: SetupFlowPhase.failed,
        code: 'vault_recovery_interrupted',
      );
      native.terminations
          .putIfAbsent(owner.generation, Completer<SetupFlowSnapshot>.new)
          .complete(terminal);
      await nextMicrotasks();
      expect(native.terminationWaits, 1);
      expect(
        failure,
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'vault_recovery_interrupted',
        ),
      );
      expect(flow.active, isFalse);
      expect(flow.publicFrame, isNull);
      expect(native.continues, 0);
      expect(native.cancellations, 0);
    },
  );

  test(
    'late termination from a cancelled owner cannot settle its successor',
    () async {
      final native = ControlledSetupClient();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      final first = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
      await nextMicrotasks();
      final oldOwner = native.owner!;
      final oldTerminal = native.receipt(SetupFlowPhase.cancelled, revision: 2);
      await flow.cancel();
      expect(await first, RecoveryOutcome.cancelled);
      final second = flow.run(
        RecoveryMode.restore,
        RecoveryProfile.iosKeychain,
      );
      await nextMicrotasks();
      final current = flow.publicFrame;
      native.terminations[oldOwner.generation]!.complete(oldTerminal);
      await nextMicrotasks();
      expect(flow.active, isTrue);
      expect(flow.publicFrame, same(current));
      expect(native.cancellations, 1);
      native.terminations[native.owner!.generation]!.complete(
        native.receipt(SetupFlowPhase.cancelled, revision: 2),
      );
      await nextMicrotasks();
      expect(await second, RecoveryOutcome.cancelled);
      expect(native.cancellations, 1);
    },
  );

  test(
    'retained public owner enables Continue only after exact rendered ACK',
    () async {
      final native = ControlledSetupClient();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      final running = flow.run(
        RecoveryMode.create,
        RecoveryProfile.iosKeychain,
      );
      await nextMicrotasks();
      expect(flow.active, isTrue);
      expect(flow.nativeCovered, isFalse);
      await flow.continueFlow();
      expect(native.continues, 0);
      final frame = flow.publicFrame!;
      await flow.acknowledgeFrame(frame);
      await flow.acknowledgeFrame(frame);
      expect(native.acks, [frame]);
      expect(flow.canContinue, isTrue);
      flow.selectMethod(SetupCredentialMethod.password);
      flow.selectBiometrics(true);
      await flow.continueFlow();
      expect(await running, RecoveryOutcome.completed);
      expect(native.continues, 1);
      expect(flow.active, isFalse);
    },
  );

  test(
    'iOS Set Back retains owner and requires the new public frame ACK',
    () async {
      final native = ControlledSetupClient()..continueReply = Completer();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      final running = flow.run(
        RecoveryMode.restore,
        RecoveryProfile.iosKeychain,
      );
      await nextMicrotasks();
      final first = flow.publicFrame!;
      await flow.acknowledgeFrame(first);
      final continuing = flow.continueFlow();
      expect(flow.nativeCovered, isTrue);
      expect(flow.publicFrame, isNull);
      final returned = native.receipt(SetupFlowPhase.lockChoice);
      native.continueReply!.complete(returned);
      await continuing;
      expect(flow.publicFrame, same(returned));
      expect(flow.method, SetupCredentialMethod.password);
      expect(flow.useBiometrics, isTrue);
      expect(flow.canContinue, isFalse);
      await flow.acknowledgeFrame(first);
      expect(flow.canContinue, isFalse);
      await flow.acknowledgeFrame(returned);
      expect(flow.canContinue, isTrue);
      await flow.cancel();
      expect(await running, RecoveryOutcome.cancelled);
    },
  );

  test(
    'public cancel conceals immediately and joins exact native cleanup',
    () async {
      final native = ControlledSetupClient()..cancelReply = Completer();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      final running = flow.run(RecoveryMode.create, RecoveryProfile.androidTee);
      await nextMicrotasks();
      final frame = flow.publicFrame!;
      final cancel = flow.cancel();
      expect(flow.publicFrame, isNull);
      expect(flow.nativeCovered, isTrue);
      await flow.acknowledgeFrame(frame);
      expect(native.acks, isEmpty);
      await flow.continueFlow();
      expect(native.continues, 0);
      expect(flow.active, isTrue);
      native.cancelReply!.complete(
        native.receipt(SetupFlowPhase.cancelled, revision: 2),
      );
      await cancel;
      expect(await running, RecoveryOutcome.cancelled);
      expect(native.cancellations, 1);
    },
  );

  test('actual completed publication wins cancel and stale continue cannot affect successor', () async {
    final native = ControlledSetupClient()..continueReply = Completer();
    final flow = SetupFlowController(native);
    addTearDown(flow.dispose);
    final firstRun = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    await nextMicrotasks();
    await flow.acknowledgeFrame(flow.publicFrame!);
    final oldContinue = flow.continueFlow();
    final oldCompleted = native.receipt(SetupFlowPhase.completed);
    native.cancelReply = Completer()..complete(oldCompleted);
    await flow.cancel();
    expect(await firstRun, RecoveryOutcome.completed);
    native.cancelReply = null;
    final secondRun = flow.run(
      RecoveryMode.restore,
      RecoveryProfile.iosKeychain,
    );
    await nextMicrotasks();
    final successor = flow.publicFrame!;
    native.continueReply!.complete(oldCompleted);
    await oldContinue;
    expect(flow.publicFrame, same(successor));
    expect(flow.cleanupUncertain, isFalse);
    await flow.cancel();
    expect(await secondRun, RecoveryOutcome.cancelled);
  });

  test('unknown cancellation receipt blocks replacement instead of proving cleanup', () async {
    final native = ControlledSetupClient();
    final flow = SetupFlowController(native);
    addTearDown(flow.dispose);
    final running = flow.run(RecoveryMode.create, RecoveryProfile.androidTee);
    final failed = expectLater(
      running,
      throwsA(
        isA<NativeFailure>().having((e) => e.code, 'code', 'vault_storage'),
      ),
    );
    await nextMicrotasks();
    native.cancelReply = Completer()
      ..complete(
        SetupFlowSnapshot(
          id: native.owner!.id,
          generation: 1,
          phase: SetupFlowPhase.absent,
        ),
      );
    await flow.cancel();
    await failed;
    expect(flow.cleanupUncertain, isTrue);
    await expectLater(
      flow.run(RecoveryMode.create, RecoveryProfile.androidTee),
      throwsA(isA<NativeFailure>()),
    );
  });

  test(
    'cancel during begin joins the accepted owner without showing Lock',
    () async {
      final native = ControlledSetupClient()..beginReply = Completer();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      final running = flow.run(
        RecoveryMode.create,
        RecoveryProfile.iosKeychain,
      );
      final cancel = flow.cancel();
      native.beginReply!.complete(native.owner!);
      await cancel;
      expect(await running, RecoveryOutcome.cancelled);
      expect(flow.publicFrame, isNull);
      expect(native.cancellations, 1);
    },
  );
}
