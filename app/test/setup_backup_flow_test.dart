import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

final class BackupClient implements RecoveryClient {
  late SetupFlowSnapshot owner;
  int generation = 0, cancellations = 0, waits = 0;
  final actions = <SetupBackupAction>[];
  SetupFlowSnapshot? next, cancellation;
  Completer<SetupFlowSnapshot> completion = Completer();
  bool failSavingAck = false;
  final terminations = <int, Completer<SetupFlowSnapshot>>{};

  @override
  Future<SetupFlowSnapshot> awaitTermination(SetupFlowSnapshot owner) =>
      terminations
          .putIfAbsent(owner.generation, Completer<SetupFlowSnapshot>.new)
          .future;

  SetupFlowSnapshot receipt(SetupFlowPhase phase, int revision) =>
      SetupFlowSnapshot(
        id: owner.id,
        generation: owner.generation,
        revision: revision,
        phase: phase,
        biometricNotice: phase == SetupFlowPhase.backupIntroduction
            ? SetupBiometricNotice.later
            : null,
      );

  @override
  Future<SetupFlowSnapshot> begin(
    String id,
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async => owner = SetupFlowSnapshot(
    id: id,
    generation: ++generation,
    revision: 1,
    phase: SetupFlowPhase.lockChoice,
    method: SetupCredentialMethod.pin,
    useBiometrics: false,
    biometricName: 'Face ID',
    biometricAvailability: SetupBiometricAvailability.available,
  );

  @override
  Future<void> acknowledgeFrame(SetupFlowSnapshot frame) async {
    if (failSavingAck && frame.phase == SetupFlowPhase.saving) {
      throw const NativeFailure('vault_expired');
    }
  }

  @override
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot frame,
    SetupCredentialMethod method,
    bool useBiometrics,
  ) async => next!;

  @override
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot frame,
    SetupBackupAction action,
  ) async {
    actions.add(action);
    return next!;
  }

  @override
  Future<SetupFlowSnapshot> awaitCompletion(SetupFlowSnapshot saving) {
    waits++;
    return completion.future;
  }

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot frame) async {
    cancellations++;
    return cancellation ?? receipt(SetupFlowPhase.cancelled, 20);
  }

  @override
  Future<SetupFlowSnapshot> read(SetupFlowSnapshot frame) async => frame;
}

Future<void> flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'idle acknowledged Backup receives native termination without an action',
    () async {
      final client = BackupClient();
      final flow = SetupFlowController(client);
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
      await flush();
      await flow.acknowledgeFrame(flow.publicFrame!);
      client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
      await flow.continueFlow();
      await flow.acknowledgeFrame(flow.publicFrame!);
      client.terminations
          .putIfAbsent(
            client.owner.generation,
            Completer<SetupFlowSnapshot>.new,
          )
          .complete(
            SetupFlowSnapshot(
              id: client.owner.id,
              generation: client.owner.generation,
              revision: 4,
              phase: SetupFlowPhase.failed,
              code: 'vault_screen_capture_active',
            ),
          );
      await flush();
      expect(
        failure,
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'vault_screen_capture_active',
        ),
      );
      expect(flow.active, isFalse);
      expect(flow.publicFrame, isNull);
      expect(client.actions, isEmpty);
      expect(client.cancellations, 0);
    },
  );

  test('terminal wait sends only exact owner and rejects malformed or nonterminal receipts', () async {
    final client = PlatformRecoveryClient();
    final id = 'ab' * 32;
    final owner = SetupFlowSnapshot(
      id: id,
      generation: 7,
      revision: 1,
      phase: SetupFlowPhase.lockChoice,
    );
    final receipt = <String, Object>{
      'version': 1,
      'id': id,
      'generation': 7,
      'revision': 2,
      'phase': 'failed',
      'code': 'vault_recovery_interrupted',
    };
    Map<String, Object> response = receipt;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'awaitSetupTermination');
      expect(call.arguments, {'version': 1, 'id': id, 'generation': 7});
      return response;
    });
    expect(
      (await client.awaitTermination(owner)).code,
      'vault_recovery_interrupted',
    );
    for (final invalid in [
      {...receipt, 'id': 'cd' * 32},
      {...receipt, 'generation': 8},
      {...receipt, 'revision': 1},
      {...receipt, 'revision': 2.0},
      {
        ...receipt,
        'secret': <int>[1],
      },
      <String, Object>{
        'version': 1,
        'id': id,
        'generation': 7,
        'phase': 'absent',
      },
      <String, Object>{
        'version': 1,
        'id': id,
        'generation': 7,
        'revision': 2,
        'phase': 'nativeFlow',
      },
    ]) {
      response = invalid;
      await expectLater(
        client.awaitTermination(owner),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test(
    'public backup actions require their own exact frame ACK and phase',
    () async {
      final client = BackupClient();
      final flow = SetupFlowController(client);
      addTearDown(flow.dispose);
      final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
      await flush();
      await flow.acknowledgeFrame(flow.publicFrame!);
      client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
      await flow.continueFlow();
      final intro = flow.publicFrame!;
      expect(flow.canEdit, isFalse);
      await flow.continueBackup(SetupBackupAction.revealWords);
      expect(client.actions, isEmpty);
      await flow.acknowledgeFrame(intro);
      await flow.continueBackup(SetupBackupAction.save);
      expect(client.actions, isEmpty);
      client.next = client.receipt(SetupFlowPhase.backupExhausted, 5);
      await flow.continueBackup(SetupBackupAction.revealWords);
      expect(flow.canActOnBackup, isFalse);
      await flow.acknowledgeFrame(intro);
      expect(flow.canActOnBackup, isFalse);
      await flow.acknowledgeFrame(flow.publicFrame!);
      client.next = client.receipt(SetupFlowPhase.backupConfirmed, 7);
      await flow.continueBackup(SetupBackupAction.showWordsAgain);
      expect(client.actions, [
        SetupBackupAction.revealWords,
        SetupBackupAction.showWordsAgain,
      ]);
      await flow.cancel();
      expect(await run, RecoveryOutcome.cancelled);
    },
  );

  for (final failAck in [false, true]) {
    test(
      'accepted saving waits once and completes without a visual ACK; failed ACK=$failAck',
      () async {
        final client = BackupClient()..failSavingAck = failAck;
        final flow = SetupFlowController(client);
        addTearDown(flow.dispose);
        final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
        await flush();
        await flow.acknowledgeFrame(flow.publicFrame!);
        client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
        await flow.continueFlow();
        await flow.acknowledgeFrame(flow.publicFrame!);
        client.next = client.receipt(SetupFlowPhase.backupConfirmed, 5);
        await flow.continueBackup(SetupBackupAction.revealWords);
        await flow.acknowledgeFrame(flow.publicFrame!);
        client.next = client.receipt(SetupFlowPhase.saving, 6);
        await flow.continueBackup(SetupBackupAction.save);
        final saving = flow.publicFrame!;
        expect(flow.canGoBack, isFalse);
        expect(flow.canActOnBackup, isFalse);
        expect(client.waits, 1);
        if (failAck) await flow.acknowledgeFrame(saving);
        expect(client.cancellations, 0);
        await flow.continueBackup(SetupBackupAction.save);
        expect(
          client.actions.where((a) => a == SetupBackupAction.save).length,
          1,
        );
        client.completion.complete(client.receipt(SetupFlowPhase.completed, 7));
        expect(await run, RecoveryOutcome.completed);
        await flow.acknowledgeFrame(saving);
        expect(client.cancellations, 0);
        expect(flow.cleanupUncertain, isFalse);
      },
    );
  }

  test(
    'restore never accepts public backup as authority and joins exact cleanup',
    () async {
      final client = BackupClient();
      final flow = SetupFlowController(client);
      addTearDown(flow.dispose);
      final run = flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain);
      final failed = expectLater(run, throwsA(isA<NativeFailure>()));
      await flush();
      await flow.acknowledgeFrame(flow.publicFrame!);
      client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
      await flow.continueFlow();
      await failed;
      expect(flow.publicFrame, isNull);
      expect(client.cancellations, 1);
      expect(client.waits, 0);
    },
  );

  test('completed saving wins lifecycle cancel and its late waiter cannot affect a successor', () async {
    final client = BackupClient();
    final flow = SetupFlowController(client);
    addTearDown(flow.dispose);
    final first = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    await flush();
    await flow.acknowledgeFrame(flow.publicFrame!);
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    await flow.acknowledgeFrame(flow.publicFrame!);
    client.next = client.receipt(SetupFlowPhase.backupConfirmed, 5);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await flow.acknowledgeFrame(flow.publicFrame!);
    client.next = client.receipt(SetupFlowPhase.saving, 6);
    await flow.continueBackup(SetupBackupAction.save);
    final completed = client.receipt(SetupFlowPhase.completed, 7);
    final oldWait = client.completion;
    client.cancellation = completed;
    await flow.cancel();
    expect(await first, RecoveryOutcome.completed);
    client.cancellation = null;
    final second = flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain);
    await flush();
    final successor = flow.publicFrame!;
    oldWait.complete(completed);
    await flush();
    expect(flow.publicFrame, same(successor));
    expect(flow.cleanupUncertain, isFalse);
    await flow.cancel();
    expect(await second, RecoveryOutcome.cancelled);
  });

  test('missing saving result requires exact cleanup and storage failure blocks replacement', () async {
    final client = BackupClient();
    final flow = SetupFlowController(client);
    addTearDown(flow.dispose);
    final running = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    final failed = expectLater(
      running,
      throwsA(
        isA<NativeFailure>().having((e) => e.code, 'code', 'vault_storage'),
      ),
    );
    await flush();
    await flow.acknowledgeFrame(flow.publicFrame!);
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    await flow.acknowledgeFrame(flow.publicFrame!);
    client.next = client.receipt(SetupFlowPhase.backupConfirmed, 5);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await flow.acknowledgeFrame(flow.publicFrame!);
    client.next = client.receipt(SetupFlowPhase.saving, 6);
    await flow.continueBackup(SetupBackupAction.save);
    client.cancellation = SetupFlowSnapshot(
      id: client.owner.id,
      generation: client.owner.generation,
      revision: 7,
      phase: SetupFlowPhase.failed,
      code: 'vault_storage',
    );
    client.completion.complete(
      SetupFlowSnapshot(
        id: client.owner.id,
        generation: client.owner.generation,
        phase: SetupFlowPhase.absent,
      ),
    );
    await failed;
    expect(client.cancellations, 1);
    expect(flow.cleanupUncertain, isTrue);
    await expectLater(
      flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain),
      throwsA(isA<NativeFailure>()),
    );
  });

  test(
    'backup wire has closed notices, no extra secret data and exact actions',
    () async {
      final id = 'a' * 64;
      Map<String, Object> packet(String phase, int revision) => {
        'version': 1,
        'id': id,
        'generation': 7,
        'revision': revision,
        'phase': phase,
      };
      for (final notice in ['none', 'later']) {
        final frame = SetupFlowSnapshot.parse({
          ...packet('backupIntroduction', 3),
          'biometricNotice': notice,
        }, id);
        expect(frame.biometricNotice!.name, notice);
      }
      for (final invalid in <Map<String, Object>>[
        packet('backupIntroduction', 3),
        {
          ...packet('backupIntroduction', 3),
          'biometricNotice': 'provider error',
        },
        {
          ...packet('backupConfirmed', 5),
          'words': ['synthetic'],
        },
        {...packet('backupExhausted', 5), 'wordCount': 24},
        {...packet('saving', 6), 'biometricNotice': 'none'},
      ]) {
        expect(
          () => SetupFlowSnapshot.parse(invalid, id),
          throwsA(isA<NativeFailure>()),
        );
      }
      final client = PlatformRecoveryClient();
      for (final action in SetupBackupAction.values) {
        final frame = SetupFlowSnapshot.parse({
          ...packet(action.phase.name, 5),
          if (action == SetupBackupAction.revealWords)
            'biometricNotice': 'none',
        }, id);
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'continueSetupFlow');
          expect(call.arguments, {
            'version': 1,
            'id': id,
            'generation': 7,
            'revision': 5,
            'action': action.name,
          });
          return packet(
            action == SetupBackupAction.save ? 'saving' : 'backupConfirmed',
            action == SetupBackupAction.save ? 6 : 7,
          );
        });
        await client.continueBackup(frame, action);
      }
      final saving = SetupFlowSnapshot.parse(packet('saving', 6), id);
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'awaitSetupCompletion');
        expect(call.arguments, {
          'version': 1,
          'id': id,
          'generation': 7,
          'revision': 6,
        });
        return packet('completed', 7);
      });
      expect(
        (await client.awaitCompletion(saving)).phase,
        SetupFlowPhase.completed,
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => packet('completed', 6),
      );
      await expectLater(
        client.awaitCompletion(saving),
        throwsA(isA<NativeFailure>()),
      );
    },
  );
}
