import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_backup_flow_test.dart' show BackupClient, flush;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    native.next = native.receipt(SetupFlowPhase.backupExhausted, 5);
    await flow.continueBackup(SetupBackupAction.beginQuiz);
    native.next = native.receipt(SetupFlowPhase.wordsReady, 6);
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
