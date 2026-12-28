import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/credential_terminal_fixture.dart';
import 'support/design_capture.dart';
import 'support/quiz_display_actor.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  testWidgets(
    'each public setup action refused under transient cover works on the next tap',
    (tester) async {
      TestWidgetsFlutterBinding.ensureInitialized()
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final words = QuizDisplayActor();
      addTearDown(words.dispose);
      final rig = RetirementRig(
        recoveryClient: PlatformRecoveryClient(
          credentialOperations: const TerminalCredentialRunner(),
        ),
      )..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      await rig.app.inspectProtection();
      late String id;
      var revision = 1, phase = 'lockChoice', cancels = 0;
      final refused = <String>{};
      final calls = <String>[];
      final revisions = <String, List<Object?>>{};
      final terminal = Completer<Map<String, Object>>();
      Map<String, Object> packet(String value, int rev) => {
        'version': 1,
        'id': id,
        'generation': 11,
        'revision': rev,
        'phase': value,
        if (value == 'lockChoice') ...{
          'method': 'pin',
          'useBiometrics': false,
          'biometricName': 'Fingerprint',
          'biometricAvailability': 'available',
        },
        if (value == 'quizReady') ...{'round': 1, 'triesLeft': 3},
      };
      mockCredentialMethods(messenger, channel, (call) async {
        if (call.method == 'readScreenLockAdvice') {
          return {'version': 1, 'state': 'set'};
        }
        final args = call.arguments as Map;
        switch (call.method) {
          case 'beginSetupFlow':
            id = args['id'] as String;
            return packet(phase, revision);
          case 'awaitSetupTermination':
            return terminal.future;
          case 'continueSetupFlow':
            final action = args['action'] as String? ?? 'lock';
            calls.add(action);
            (revisions[action] ??= []).add(args['revision']);
            // Android's reply when the tap reaches native after onPause.
            if (action != 'beginQuiz' && refused.add(action)) {
              throw PlatformException(code: 'vault_inactive');
            }
            switch (action) {
              case 'lock':
                phase = 'backupIntroduction';
                revision = 3;
              case 'revealWords':
                phase = 'wordsReady';
                revision = 4;
              case 'beginQuiz':
                phase = 'quizReady';
                revision = 5;
              case 'save':
                phase = 'saving';
                revision = (args['revision'] as int) + 1;
            }
            return packet(phase, revision);
          case 'awaitSetupCompletion':
            return terminal.future;
          case 'cancelSetupFlow':
            cancels++;
            return packet('cancelled', revision + 1);
          default:
            fail('Unexpected public backup command ${call.method}');
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app, wordClient: words),
        ),
      );
      final launched = rig.app.launchRecovery(RecoveryMode.create);
      await tester.pumpAndSettle();

      Future<void> tapTwice(String control, String action) async {
        await tester.ensureVisible(vaultControl(control));
        await tester.tap(vaultControl(control));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call == action), hasLength(1));
        expect(cancels, 0, reason: '$action refusal must not cancel setup');
        expect(rig.app.setupFlow.active, isTrue);
        expect(vaultControl(control).hitTestable(), findsOneWidget);
        await tester.tap(vaultControl(control));
        await tester.pumpAndSettle();
        expect(calls.where((call) => call == action), hasLength(2));
        expect(
          revisions[action]!.toSet(),
          hasLength(1),
          reason: 'The retry uses the same parent frame',
        );
      }

      await tapTwice(VaultSemanticIds.setupLockContinue, 'lock');
      expect(find.byType(SetupBackupIntroductionScreen), findsOneWidget);
      await tapTwice(VaultSemanticIds.setupBackupRevealWords, 'revealWords');
      for (var i = 0; i < 4; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await tester.pumpAndSettle();
      await tester.tap(vaultControl('vault.wordDisplay.continue'));
      await tester.pumpAndSettle();
      expect(find.byType(QuizDisplayScreen), findsOneWidget);
      for (var round = 1; round <= 24; round++) {
        await tester.tap(vaultControl('vault.quizDisplay.option.1'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pumpAndSettle();
      }
      expect(words.answers, 24);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await tester.pumpAndSettle();
      expect(find.byType(SetupBackupConfirmedScreen), findsOneWidget);
      await tapTwice(VaultSemanticIds.setupBackupSave, 'save');
      expect(
        tester
            .widget<SetupBackupConfirmedScreen>(
              find.byType(SetupBackupConfirmedScreen),
            )
            .saving,
        isTrue,
      );
      expect(rig.app.setupFlow.publicFrame?.phase, SetupFlowPhase.saving);
      expect(cancels, 0);
      terminal.complete(packet('cancelled', revision + 1));
      await tester.pumpAndSettle();
      await launched;
      expect(tester.takeException(), isNull);
    },
  );
}
