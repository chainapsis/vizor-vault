import 'support/credential_terminal_fixture.dart';
import 'support/quiz_display_actor.dart';

import 'package:vizor_vault/core/native/quiz_display_contract.dart';

import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/badge_note.dart';
import 'package:vizor_vault/features/recovery/widgets/word_display_surface.dart';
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
      Map? terminationArguments;
      var revision = 1, phase = 'lockChoice', waits = 0, cancels = 0;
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
              expect(words.releases, 1);
              phase = 'quizReady';
              revision = 5;
              return packet(phase, revision);
            }
            expect(args['action'], 'save');
            phase = 'saving';
            revision = (args['revision'] as int) + 1;
            return acceptedSave.future;
          case 'awaitSetupCompletion':
            waits++;
            expect(args, {
              'version': 1,
              'id': id,
              'generation': 11,
              'revision': revision,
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
      Future<void> expectEdgeIgnored() async {
        final frame = rig.app.setupFlow.publicFrame;
        final touch = await tester.startGesture(const Offset(2, 320));
        await touch.moveBy(const Offset(160, 0));
        await tester.pump();
        expect(find.byKey(const ValueKey('vault-back-veil')), findsNothing);
        await touch.up();
        await tester.pumpAndSettle();
        expect(rig.app.setupFlow.publicFrame, same(frame));
        expect(find.text('Discard this setup?'), findsNothing);
        expect(cancels, 0);
      }

      final launched = rig.app.launchRecovery(RecoveryMode.create);
      await tester.pumpAndSettle();
      expect(terminationArguments, {'version': 1, 'id': id, 'generation': 11});
      await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
      await tester.pumpAndSettle();
      expect(find.byType(SetupBackupIntroductionScreen), findsOneWidget);
      await expectEdgeIgnored();
      expect(
        find.text('You can turn this on later in Settings › Unlock method.'),
        findsNothing,
      );
      expect(
        vaultControl(VaultSemanticIds.screenSetupBackupIntroduction),
        findsOneWidget,
      );
      const hinge = Rect.fromLTWH(420, 0, 24, 800);
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: hinge,
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      await tester.pumpAndSettle();
      final surface = find.byType(WordDisplaySurface);
      final introduction = tester.element(surface);
      final reveal = vaultControl(VaultSemanticIds.setupBackupRevealWords);
      final back = vaultControl(VaultSemanticIds.actionBack);
      final card = find.byType(RecoveryWordCard);
      final bounds = tester.getRect(card);
      for (final target in [back, card, find.byType(BadgeNote), reveal]) {
        expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
      }
      expect(back.hitTestable(), findsOneWidget);
      expect(reveal.hitTestable(), findsOneWidget);
      expect(find.text('******'), findsNWidgets(24));
      await tester.tap(reveal);
      await tester.pump();
      // The first payload has not arrived in this frame: retain the public
      // introduction with its action disabled, then adopt the word surface.
      expect(find.byType(SetupBackupIntroductionScreen), findsOneWidget);
      expect(
        tester
            .widget<SetupBackupIntroductionScreen>(
              find.byType(SetupBackupIntroductionScreen),
            )
            .onShowWords,
        isNull,
      );
      expect(find.byType(WordDisplayScreen), findsOneWidget);
      expect(tester.element(surface), same(introduction));
      expect(tester.getRect(card), bounds);
      expect(find.text('******'), findsNWidgets(24));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(find.byType(SetupBackupIntroductionScreen), findsNothing);
      expect(tester.element(surface), same(introduction));
      tester.view.reset();
      await tester.pumpAndSettle();
      await expectEdgeIgnored();
      final release = words.heldRelease = Completer<QuizDisplayReply>();
      final advance = words.heldAdvance = Completer<QuizDisplayReply>();
      await tester.tap(vaultControl('vault.wordDisplay.continue'));
      await tester.pump();
      expect(words.delivered!.disposed, isTrue);
      expect(find.text('******'), findsNothing);
      release.complete(const SetupWordsRetired(false));
      await tester.pumpAndSettle();
      expect(find.text('******'), findsNothing);
      expect(words.advances, 1);
      words.heldAdvance = null;
      advance.complete(publicQuizChoices(rig.app.setupFlow.publicFrame!));
      await tester.pumpAndSettle();
      expect(find.byType(QuizDisplayScreen), findsOneWidget);
      expect(rig.app.setupFlow.publicFrame!.phase, SetupFlowPhase.quizReady);
      await expectEdgeIgnored();
      final semantics = tester.ensureSemantics();
      try {
        for (var round = 1; round <= 24; round++) {
          expect(find.bySemanticsLabel('Select word $round'), findsOneWidget);
          await tester.tap(vaultControl('vault.quizDisplay.option.1'));
          await tester.pump();
          expect(
            rig.app.setupFlow.publicFrame!.phase,
            SetupFlowPhase.quizReady,
            reason:
                'Answer feedback cannot enable Save before terminal advance',
          );
          await tester.pump(const Duration(milliseconds: 260));
          await tester.pumpAndSettle();
        }
      } finally {
        semantics.dispose();
      }
      expect(words.answers, 24);
      expect(words.advances, 25);
      expect(
        vaultControl(VaultSemanticIds.screenSetupBackupConfirmed),
        findsOneWidget,
      );
      await expectEdgeIgnored();
      await tester.tap(vaultControl(VaultSemanticIds.setupBackupSave));
      await tester.pump();
      await rig.app.goBack();
      expect(cancels, 0, reason: 'Save reply handoff also excludes user Back');
      acceptedSave.complete(packet('saving', revision));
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
      terminal.complete(packet('cancelled', revision + 1));
      await tester.pumpAndSettle();
      await launched;
      expect(rig.app.setupFlow.active, isFalse);
      expect(rig.app.recoveryBusy, isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
