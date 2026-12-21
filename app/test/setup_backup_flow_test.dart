import 'support/credential_terminal_fixture.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

final class BackupClient implements RecoveryClient {
  @override
  Future<SetupFlowSnapshot> resumeDisplay(SetupFlowSnapshot suspended) async =>
      next!;
  late SetupFlowSnapshot owner;
  int generation = 0, cancellations = 0, waits = 0;
  final actions = <SetupBackupAction>[];
  SetupFlowSnapshot? next, cancellation;
  Object? cancellationFailure, backupFailure;
  Completer<SetupFlowSnapshot>? pendingCancellation;
  Completer<SetupFlowSnapshot> completion = Completer();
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
    if (backupFailure case final failure?) throw failure;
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
    if (cancellationFailure case final failure?) throw failure;
    if (pendingCancellation case final pending?) return pending.future;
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

Future<void> completeBackupQuiz(
  SetupFlowController flow,
  BackupClient client,
  SetupFlowPhase outcome,
) async {
  final words = flow.publicFrame!;
  client.next = SetupFlowSnapshot(
    id: words.id,
    generation: words.generation,
    revision: words.revision! + 1,
    phase: SetupFlowPhase.quizReady,
    round: outcome == SetupFlowPhase.backupConfirmed ? 24 : 1,
    triesLeft: 1,
  );
  await flow.startQuiz(words, () async {});
  final admitted = flow.publicFrame!;
  flow.completeQuiz(admitted, client.receipt(outcome, admitted.revision! + 1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  test('idle Backup receives native termination without an action', () async {
    final client = BackupClient();
    final flow = SetupFlowController(client);
    addTearDown(flow.dispose);
    Object? failure;
    final running = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    unawaited(
      running.then<void>(
        (_) {},
        onError: (Object error) {
          failure = error;
        },
      ),
    );
    await flush();
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    client.terminations
        .putIfAbsent(client.owner.generation, Completer<SetupFlowSnapshot>.new)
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
  });

  test('terminal wait sends only exact owner and rejects malformed or nonterminal receipts', () async {
    final client = PlatformRecoveryClient(
      credentialOperations: const TerminalCredentialRunner(),
    );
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
    mockCredentialMethods(messenger, channel, (call) async {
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

  test('public backup actions require their exact native phase without a visual ACK', () async {
    final client = BackupClient();
    final flow = SetupFlowController(client);
    addTearDown(flow.dispose);
    final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    await flush();
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    expect(flow.canEdit, isFalse);
    await flow.continueBackup(SetupBackupAction.save);
    expect(client.actions, isEmpty);
    client.next = client.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await completeBackupQuiz(flow, client, SetupFlowPhase.backupExhausted);
    expect(flow.canActOnBackup, isTrue);
    client.next = client.receipt(SetupFlowPhase.wordsReady, 7);
    await flow.continueBackup(SetupBackupAction.showWordsAgain);
    await completeBackupQuiz(flow, client, SetupFlowPhase.backupConfirmed);
    expect(client.actions, [
      SetupBackupAction.revealWords,
      SetupBackupAction.beginQuiz,
      SetupBackupAction.showWordsAgain,
      SetupBackupAction.beginQuiz,
    ]);
    await flow.cancel();
    expect(await run, RecoveryOutcome.cancelled);
  });

  for (final _ in [false]) {
    test(
      'accepted saving waits once and completes without a visual ACK',
      () async {
        final client = BackupClient();
        final flow = SetupFlowController(client);
        addTearDown(flow.dispose);
        final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
        await flush();
        client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
        await flow.continueFlow();
        client.next = client.receipt(SetupFlowPhase.wordsReady, 4);
        await flow.continueBackup(SetupBackupAction.revealWords);
        await completeBackupQuiz(flow, client, SetupFlowPhase.backupConfirmed);
        client.next = client.receipt(SetupFlowPhase.saving, 7);
        await flow.continueBackup(SetupBackupAction.save);
        expect(flow.canGoBack, isFalse);
        expect(flow.canActOnBackup, isFalse);
        expect(client.waits, 1);
        expect(client.cancellations, 0);
        await flow.continueBackup(SetupBackupAction.save);
        expect(
          client.actions.where((a) => a == SetupBackupAction.save).length,
          1,
        );
        client.completion.complete(client.receipt(SetupFlowPhase.completed, 8));
        expect(await run, RecoveryOutcome.completed);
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
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    client.next = client.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await completeBackupQuiz(flow, client, SetupFlowPhase.backupConfirmed);
    client.next = client.receipt(SetupFlowPhase.saving, 7);
    await flow.continueBackup(SetupBackupAction.save);
    final completed = client.receipt(SetupFlowPhase.completed, 8);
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
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    client.next = client.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await completeBackupQuiz(flow, client, SetupFlowPhase.backupConfirmed);
    client.next = client.receipt(SetupFlowPhase.saving, 7);
    await flow.continueBackup(SetupBackupAction.save);
    client.cancellation = SetupFlowSnapshot(
      id: client.owner.id,
      generation: client.owner.generation,
      revision: 8,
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
    'backup wire omits retired notices and has exact public fields and actions',
    () async {
      final id = 'a' * 64;
      Map<String, Object> packet(String phase, int revision) => {
        'version': 1,
        'id': id,
        'generation': 7,
        'revision': revision,
        'phase': phase,
      };
      final frame = SetupFlowSnapshot.parse(
        packet('backupIntroduction', 3),
        id,
      );
      expect(frame.phase, SetupFlowPhase.backupIntroduction);
      for (final invalid in <Map<String, Object>>[
        {...packet('backupIntroduction', 3), 'biometricNotice': 'none'},
        {...packet('backupIntroduction', 3), 'biometricNotice': 'later'},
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
      final client = PlatformRecoveryClient(
        credentialOperations: const TerminalCredentialRunner(),
      );
      for (final action in SetupBackupAction.values) {
        final frame = SetupFlowSnapshot.parse({
          ...packet(action.phase.name, 5),
        }, id);
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'continueSetupFlow');
          expect(call.arguments, {
            'version': 1,
            'id': id,
            'generation': 7,
            'revision': 5,
            'action': action.name,
          });
          return {
            ...packet(switch (action) {
              SetupBackupAction.save => 'saving',
              SetupBackupAction.beginQuiz => 'quizReady',
              _ => 'wordsReady',
            }, 7),
            if (action == SetupBackupAction.beginQuiz) 'round': 1,
            if (action == SetupBackupAction.beginQuiz) 'triesLeft': 3,
          };
        });
        await client.continueBackup(frame, action);
      }
      final settled = SetupFlowSnapshot.parse(packet('completed', 7), id);
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => packet('completed', 7),
      );
      expect(
        (await client.awaitTermination(settled)).phase,
        SetupFlowPhase.completed,
      );
      for (final stale in [packet('completed', 6), packet('cancelled', 7)]) {
        mockCredentialMethods(messenger, channel, (_) async => stale);
        await expectLater(
          client.awaitTermination(settled),
          throwsA(isA<NativeFailure>()),
        );
      }
      final saving = SetupFlowSnapshot.parse(packet('saving', 6), id);
      mockCredentialMethods(messenger, channel, (call) async {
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
      mockCredentialMethods(
        messenger,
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
