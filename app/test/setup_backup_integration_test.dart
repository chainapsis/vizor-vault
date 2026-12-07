import 'support/credential_terminal_fixture.dart';
import 'support/word_display_actor.dart';

import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  testWidgets(
    'native public facts enable local actions and saving keeps the same disabled ground',
    (tester) async {
      TestWidgetsFlutterBinding.ensureInitialized()
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final words = WordDisplayActor();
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
      Map? terminationArguments;
      var revision = 1, phase = 'lockChoice', waits = 0, cancels = 0;
      final nativeQuiz = Completer<Map<String, Object>>();
      final terminal = Completer<Map<String, Object>>();
      final acceptedSave = Completer<Map<String, Object>>();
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
        if (value == 'backupIntroduction') 'biometricNotice': 'later',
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
            terminationArguments = Map<Object?, Object?>.from(args);
            return terminal.future;
          case 'continueSetupFlow':
            if (args.containsKey('method')) {
              phase = 'backupIntroduction';
              revision = 3;
              return packet(phase, revision);
            }
            if (args['action'] == 'revealWords') {
              phase = 'wordsReady';
              revision = 4;
              return packet(phase, revision);
            }
            if (args['action'] == 'beginQuiz') {
              expect(words.delivered!.disposed, isTrue);
              words.end(WordDisplayEnd.continued);
              return nativeQuiz.future;
            }
            expect(args['action'], 'save');
            phase = 'saving';
            revision = 6;
            return acceptedSave.future;
          case 'awaitSetupCompletion':
            waits++;
            expect(args, {
              'version': 1,
              'id': id,
              'generation': 11,
              'revision': 6,
            });
            return terminal.future;
          case 'cancelSetupFlow':
            cancels++;
            fail('User Back cannot cancel accepted saving');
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
      expect(terminationArguments, {'version': 1, 'id': id, 'generation': 11});
      await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
      await tester.pumpAndSettle();
      expect(find.byType(SetupBackupIntroductionScreen), findsOneWidget);
      expect(
        find.text('You can turn this on later in Settings › Unlock method.'),
        findsOneWidget,
      );
      expect(
        vaultControl(VaultSemanticIds.screenSetupBackupIntroduction),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.setupBackupRevealWords));
      await tester.pump();
      expect(find.byType(SetupBackupIntroductionScreen), findsNothing);
      expect(find.byType(WordDisplayScreen), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await tester.tap(vaultControl('vault.wordDisplay.continue'));
      await tester.pump();
      expect(words.delivered!.disposed, isTrue);
      expect(rig.app.nativePresentationCovered, isTrue);
      phase = 'backupConfirmed';
      revision = 5;
      nativeQuiz.complete(packet(phase, revision));
      await tester.pumpAndSettle();
      expect(
        vaultControl(VaultSemanticIds.screenSetupBackupConfirmed),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.setupBackupSave));
      await tester.pump();
      await rig.app.goBack();
      expect(cancels, 0, reason: 'Save reply handoff also excludes user Back');
      acceptedSave.complete(packet('saving', 6));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SetupBackupConfirmedScreen), findsOneWidget);
      expect(find.text('Backup confirmed'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.setupCommitBusy), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionBack), findsNothing);
      expect(waits, 1);
      await rig.app.goBack();
      expect(cancels, 0);
      expect(rig.app.recoveryBusy, isTrue);
      terminal.complete(packet('cancelled', 7));
      await tester.pumpAndSettle();
      await launched;
      expect(rig.app.setupFlow.active, isFalse);
      expect(rig.app.recoveryBusy, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
