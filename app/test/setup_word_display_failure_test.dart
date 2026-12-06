import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_backup_flow_test.dart' show BackupClient, flush;
import 'support/design_capture.dart';
import 'support/word_display_actor.dart';
import 'support/vault_semantic_finders.dart';
import 'retirement_controller_test.dart' show RetirementRig;

Future<void> _paintFailure(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final path in [
    'lostConsume',
    'exposureCancelThrows',
    'exposureCancelNonterminal',
  ]) {
    testWidgets(
      'W $path publishes the real setup failure guidance through AppController',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = BackupClient();
        final rig = RetirementRig(recoveryClient: native)..empty();
        final words = WordDisplayActor()
          ..heldConsume = Completer<WordDisplayReply>();
        addTearDown(() async {
          rig.dispose();
          words.delivered?.dispose();
          if (!words.terminal.isCompleted) words.end(WordDisplayEnd.cancelled);
          await words.dispose();
        });
        await rig.app.refreshInventory();
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app, wordClient: words),
          ),
        );
        var returned = false;
        unawaited(
          rig.app
              .launchRecovery(RecoveryMode.create)
              .then((_) => returned = true),
        );
        await _paintFailure(tester);
        native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
        await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
        await _paintFailure(tester);
        native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
        await tester.tap(vaultControl(VaultSemanticIds.setupBackupRevealWords));
        await _paintFailure(tester);
        if (path == 'lostConsume') {
          words.heldConsume!.completeError(
            StateError('synthetic lost consume reply'),
          );
        } else {
          if (path == 'exposureCancelThrows') {
            native.cancellationFailure = StateError(
              'synthetic lost cancellation reply',
            );
          } else {
            native.cancellation = native.receipt(SetupFlowPhase.wordsReady, 20);
          }
          words.heldConsume!.complete(words.delivered!);
          await _paintFailure(tester);
          words.end(WordDisplayEnd.exposure);
        }
        await _paintFailure(tester);
        expect(returned, isTrue);
        expect(rig.app.recoveryBusy, isFalse);
        final expected = path == 'lostConsume'
            ? AppMessage.setupIncomplete
            : AppMessage.recoveryScreenshotDiscarded;
        expect(rig.app.recoveryMessage, expected);
        expect(rig.app.setupFlow.cleanupUncertain, path != 'lostConsume');
        if (path == 'lostConsume') {
          expect(find.text(AppCopy.message(expected)), findsOneWidget);
        } else {
          // Uncertain native cleanup keeps the fault surface; preserving the
          // cause must not reopen setup or keep a word widget mounted.
          expect(rig.app.canAttemptRecovery, isFalse);
          expect(find.byType(SetupWordDisplayScreen), findsNothing);
        }
        expect(native.cancellations, 1);
        expect(words.reads.length, 1);
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );
  }
  for (final path in [
    'consume',
    'observer',
    'exposureWithCleanupFailure',
    'exposureCancelThrows',
    'exposureCancelNonterminal',
  ]) {
    testWidgets(
      'Setup $path failure survives native cancellation and owner retirement',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = BackupClient();
        final flow = SetupFlowController(native);
        final words = WordDisplayActor()
          ..heldConsume = Completer<WordDisplayReply>();
        Object? settled;
        final running = flow.run(
          RecoveryMode.create,
          RecoveryProfile.iosKeychain,
        );
        unawaited(
          running.then<void>(
            (value) {
              settled = value;
            },
            onError: (Object error) {
              settled = error;
            },
          ),
        );
        await flush();
        native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
        await flow.continueFlow();
        native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
        await flow.continueBackup(SetupBackupAction.revealWords);
        final frame = flow.publicFrame!;
        addTearDown(() async {
          flow.dispose();
          words.delivered?.dispose();
          if (!words.terminal.isCompleted) words.end(WordDisplayEnd.cancelled);
          await words.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SetupWordDisplayScreen(
              client: words,
              flow: flow,
              frame: frame,
            ),
          ),
        );
        await _paintFailure(tester);
        if (path == 'consume') {
          words.heldConsume!.completeError(
            StateError('synthetic lost consume reply'),
          );
        } else if (path == 'observer') {
          words.terminal.completeError(
            StateError('synthetic lost terminal reply'),
          );
          await _paintFailure(tester);
          words.heldConsume!.complete(words.delivered!);
        } else {
          if (path == 'exposureCancelThrows') {
            native.cancellationFailure = StateError(
              'synthetic lost cancellation reply',
            );
          } else if (path == 'exposureCancelNonterminal') {
            native.cancellation = native.receipt(SetupFlowPhase.wordsReady, 20);
          } else {
            native.cancellation = SetupFlowSnapshot(
              id: frame.id,
              generation: frame.generation,
              revision: 20,
              phase: SetupFlowPhase.failed,
              code: 'vault_storage',
            );
          }
          words.heldConsume!.complete(words.delivered!);
          await _paintFailure(tester);
          words.end(WordDisplayEnd.exposure, uncertain: true);
        }
        await _paintFailure(tester);
        expect(settled, isA<NativeFailure>());
        expect(
          (settled as NativeFailure).code,
          path.startsWith('exposure')
              ? 'vault_recovery_screenshot_exposure'
              : 'recovery_unavailable',
        );
        expect(flow.cleanupUncertain, path.startsWith('exposure'));
        if (path.startsWith('exposure')) {
          await expectLater(
            flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain),
            throwsA(
              isA<NativeFailure>().having(
                (e) => e.code,
                'fenced code',
                'vault_busy',
              ),
            ),
          );
        }
        expect(native.cancellations, 1);
        expect(flow.active, isFalse);
        expect(flow.publicFrame, isNull);
        expect(words.reads.length, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
