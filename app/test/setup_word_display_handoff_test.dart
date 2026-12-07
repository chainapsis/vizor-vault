import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_backup_flow_test.dart'
    show BackupClient, flush, completeBackupQuiz;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('setup presentation follows first word and quiz owners without ending their native purpose', () async {
    final native = BackupClient();
    final flow = SetupFlowController(native);
    addTearDown(flow.dispose);
    final running = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    await flush();
    native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
    final continuing = flow.continueFlow();
    var introduced = false;
    flow.resultPresentation!.then((_) => introduced = true);
    await continuing;
    await flush();
    expect(introduced, isTrue);
    final introduction = flow.publicFrame!;
    expect(flow.lastPublicFrame, same(introduction));
    native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
    final reveal = flow.continueBackup(SetupBackupAction.revealWords);
    var wordsReady = false;
    flow.resultPresentation!.then((_) => wordsReady = true);
    await reveal;
    await flush();
    expect(wordsReady, isFalse);
    expect(flow.lastPublicFrame, same(introduction));
    flow.wordsPublished(introduction);
    await flush();
    expect(wordsReady, isFalse);
    final words = flow.publicFrame!;
    flow.wordsPublished(words);
    await flush();
    expect(wordsReady, isTrue);
    expect(flow.ownsWordDisplay(words), isTrue);
    native.next = SetupFlowSnapshot(
      id: words.id,
      generation: words.generation,
      revision: 5,
      phase: SetupFlowPhase.quizReady,
      round: 1,
      triesLeft: 3,
    );
    final quiz = flow.startQuiz(words, () async {});
    var quizReady = false;
    flow.resultPresentation!.then((_) => quizReady = true);
    await quiz;
    flow.wordsPublished(words);
    await flush();
    expect(quizReady, isFalse);
    flow.quizPublished(flow.publicFrame!);
    await flush();
    expect(quizReady, isTrue);
    expect(flow.lastPublicFrame, same(introduction));
    await flow.cancel();
    expect(await running, RecoveryOutcome.cancelled);
  });

  test(
    'terminal setup keeps only public lock paint until caller adopts inventory',
    () async {
      final native = BackupClient();
      final flow = SetupFlowController(native);
      addTearDown(flow.dispose);
      final running = flow.run(
        RecoveryMode.restore,
        RecoveryProfile.iosKeychain,
      );
      await flush();
      final lock = flow.publicFrame!;
      native.next = native.receipt(SetupFlowPhase.completed, 3);
      final continuation = flow.continueFlow();
      var shown = false;
      flow.resultPresentation!.then((_) => shown = true);
      await continuation;
      expect(await running, RecoveryOutcome.completed);
      await flush();
      expect(flow.publicFrame, isNull);
      expect(flow.lastPublicFrame, same(lock));
      expect(shown, isFalse);
      flow.resultPresented();
      await flush();
      expect(shown, isTrue);
      expect(flow.canEdit, isFalse);
    },
  );
  test('show again uses a fresh wordsReady revision; an old borrow cannot cancel or fail its successor', () async {
    final native = BackupClient();
    final flow = SetupFlowController(native);
    addTearDown(flow.dispose);
    final running = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    await flush();
    native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    final original = flow.publicFrame!;
    expect(flow.ownsWordDisplay(original), isTrue);
    await completeBackupQuiz(flow, native, SetupFlowPhase.backupExhausted);
    native.next = native.receipt(SetupFlowPhase.wordsReady, 7);
    await flow.continueBackup(SetupBackupAction.showWordsAgain);
    final fresh = flow.publicFrame!;
    expect(fresh.id, original.id);
    expect(fresh.generation, original.generation);
    expect(fresh.revision, greaterThan(original.revision!));
    expect(flow.ownsWordDisplay(original), isFalse);
    await flow.cancelWordDisplay(original);
    await flow.failWordDisplay(
      original,
      const NativeFailure('vault_screen_capture_active'),
    );
    expect(native.cancellations, 0);
    expect(flow.publicFrame, same(fresh));
    expect(native.actions, [
      SetupBackupAction.revealWords,
      SetupBackupAction.beginQuiz,
      SetupBackupAction.showWordsAgain,
    ]);
    await flow.cancelWordDisplay(fresh);
    expect(await running, RecoveryOutcome.cancelled);
    expect(native.cancellations, 1);
  });
  test('restore cannot adopt wordsReady as creation proof', () async {
    final native = BackupClient();
    final flow = SetupFlowController(native);
    addTearDown(flow.dispose);
    final running = flow.run(RecoveryMode.restore, RecoveryProfile.iosKeychain);
    final failure = expectLater(
      running,
      throwsA(
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'invalid_recovery_result',
        ),
      ),
    );
    await flush();
    native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueFlow();
    await failure;
    expect(flow.publicFrame, isNull);
    expect(native.actions, isEmpty);
    expect(native.cancellations, 1);
  });
}
