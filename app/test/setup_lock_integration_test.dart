import 'support/credential_terminal_fixture.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';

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

  for (final action in [
    'continue',
    'back',
    'nativeInterrupt',
    'keepDefault',
    'disableShuffle',
    'enableShuffle',
    'restore',
    'previousSetup',
  ]) {
    final initiallyEnabled = action != 'enableShuffle';
    final changeShuffle = action == 'disableShuffle' || !initiallyEnabled;
    final usePin = changeShuffle || action == 'keepDefault';
    final restore = action == 'restore';
    final previous = action == 'previousSetup';
    final back = action == 'back' || restore || previous;
    final interrupted = action == 'nativeInterrupt';
    testWidgets(
      'local Lock frame needs no native visual ACK and ${interrupted
          ? 'native interruption settles without user action'
          : back
          ? 'Back drains owner ($action)'
          : usePin
          ? 'PIN setup respects the shuffle choice ($action)'
          : 'Continue records exact choices after folding'}',
      (tester) async {
        var stored = initiallyEnabled;
        var writes = 0;
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.keplr.vizor.vault/app_appearance'),
          (call) async {
            if (call.method == 'bootstrapPublicState') {
              return {
                'version': 1,
                'theme': 'system',
                'pinShuffle': stored,
                'setupComplete': previous,
                'passwordKeyboard': stored,
              };
            }
            if (call.method == 'pinShuffleSetupRead') {
              return {'version': 1, 'enabled': previous};
            }
            if (call.method == 'pinShuffleWrite') {
              writes++;
              stored = call.arguments['enabled'] as bool;
            }
            return {'version': 1, 'enabled': stored};
          },
        );
        final rig = RetirementRig(
          recoveryClient: PlatformRecoveryClient(
            credentialOperations: const TerminalCredentialRunner(),
          ),
        )..empty();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        if (restore) {
          await rig.app.beginRestore();
        } else {
          await rig.app.begin();
        }
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        final terminal = Completer<Map<String, Object>>();
        final advance = Completer<Map<String, Object>>();
        final commands = <String>[];
        late String id;
        Map? terminationArguments;
        Map<String, Object> frame({
          String phase = 'lockChoice',
          int revision = 1,
        }) => {
          'version': 1,
          'id': id,
          'generation': 9,
          'revision': revision,
          'phase': phase,
          if (phase == 'failed') 'code': 'vault_recovery_interrupted',
          if (phase == 'lockChoice') ...{
            'method': 'pin',
            'useBiometrics': false,
            'biometricName': 'Fingerprint',
            'biometricAvailability': 'available',
          },
        };
        mockCredentialMethods(messenger, channel, (call) async {
          if (call.method == 'readScreenLockAdvice') {
            return {'version': 1, 'state': 'set'};
          }
          commands.add(call.method);
          final arguments = Map<Object?, Object?>.from(call.arguments as Map)
            ..remove('operation');
          if (call.method == 'beginSetupFlow') {
            id = arguments['id'] as String;
            return frame();
          }
          if (call.method == 'awaitSetupTermination') {
            terminationArguments = Map<Object?, Object?>.from(arguments);
            return terminal.future;
          }
          if (call.method == 'continueSetupFlow') {
            expect(arguments['method'], usePin ? 'pin' : 'password');
            expect(stored, action != 'disableShuffle');
            expect(writes, changeShuffle ? 1 : 0);
            expect(arguments['useBiometrics'], !usePin);
            return advance.future;
          }
          if (call.method == 'cancelSetupFlow') {
            expect(arguments, {'version': 1, 'id': id, 'generation': 9});
            return terminal.future;
          }
          fail('Unexpected setup command ${call.method}');
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        final launched = rig.app.launchRecovery(
          restore ? RecoveryMode.restore : RecoveryMode.create,
        );
        // A native modal may return a public frame before Flutter resumes.
        rig.app.onLifecycle(AppLifecycleState.inactive);
        await tester.pumpAndSettle();
        expect(commands, ['beginSetupFlow', 'awaitSetupTermination']);
        expect(terminationArguments, {'version': 1, 'id': id, 'generation': 9});
        expect(rig.app.setupLockCanContinue, isFalse);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(find.byType(SetupLockScreen), findsOneWidget);
        expect(rig.app.recoveryBusy, isTrue);
        expect(rig.app.nativePresentationCovered, isFalse);
        expect(commands, ['beginSetupFlow', 'awaitSetupTermination']);
        final lockElement = tester.element(find.byType(SetupLockScreen));
        final scaffoldElement = tester.element(find.byType(StepScaffold));
        if (interrupted) {
          terminal.complete(frame(phase: 'failed', revision: 2));
          await tester.pumpAndSettle();
          await launched;
          expect(find.byType(SetupLockScreen), findsNothing);
          expect(rig.app.recoveryBusy, isFalse);
          expect(rig.app.setupFlow.active, isFalse);
          expect(
            commands.where(
              (c) => c == 'continueSetupFlow' || c == 'cancelSetupFlow',
            ),
            isEmpty,
          );
          expect(tester.takeException(), isNull);
          return;
        }
        final control = vaultControl(VaultSemanticIds.setupPinShuffle);
        expect(control, restore || previous ? findsNothing : findsOneWidget);
        void expectShuffle(bool enabled) {
          expect(
            tester
                .getSemantics(control)
                .getSemanticsData()
                .flagsCollection
                .isToggled,
            enabled ? ui.Tristate.isTrue : ui.Tristate.isFalse,
          );
        }

        if (usePin) {
          await tester.ensureVisible(control);
          await tester.pumpAndSettle();
          expectShuffle(initiallyEnabled);
          if (changeShuffle) {
            await tester.tap(control);
            await tester.pumpAndSettle();
            expectShuffle(!initiallyEnabled);
          }
          expect(stored, initiallyEnabled);
          expect(writes, 0);
          await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
        } else if (back) {
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        } else {
          await tester.tap(
            vaultControl(VaultSemanticIds.setupLockMethodPassword),
          );
          await tester.tap(
            vaultControl(VaultSemanticIds.setupLockBiometricsSwitch),
          );
          await tester.pump();
          expect(
            tester.element(find.byType(SetupLockScreen)),
            same(lockElement),
            reason: 'Choice edits retain the page',
          );

          expect(control, findsNothing);
          // Fold between selection and submission without reopening the flow.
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
          expect(
            tester.element(find.byType(StepScaffold)),
            same(scaffoldElement),
          );
          for (final id in [
            VaultSemanticIds.actionBack,
            VaultSemanticIds.setupLockMethodPin,
            VaultSemanticIds.setupLockMethodPassword,
            VaultSemanticIds.setupLockBiometricsSwitch,
            VaultSemanticIds.setupLockContinue,
          ]) {
            final control = vaultControl(id);
            expect(control.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(control).right,
              lessThanOrEqualTo(hinge.left),
            );
          }
          await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
        }
        await tester.pump();
        // Native admission/cancellation keeps safe public paint, but no local
        // choice can be changed or submitted again while its owner drains.
        expect(find.byType(SetupLockScreen), findsOneWidget);
        if (!back) {
          expect(
            tester.element(find.byType(SetupLockScreen)),
            same(lockElement),
            reason: 'Pending native work retains the page',
          );
        }
        final held = tester.widget<SetupLockScreen>(
          find.byType(SetupLockScreen),
        );
        expect(held.onContinue, isNotNull);
        expect(held.onMethodChanged, isNotNull);
        expect(held.onUseBiometricsChanged, isNotNull);
        expect(
          vaultControl(VaultSemanticIds.setupLockContinue).hitTestable(),
          findsNothing,
        );
        if (!back) {
          expect(
            tester
                .widgetList<Opacity>(
                  find.ancestor(
                    of: find.text('Password'),
                    matching: find.byType(Opacity),
                  ),
                )
                .map((opacity) => opacity.opacity),
            everyElement(1),
            reason: 'Native waiting blocks taps while retaining opaque choices',
          );
        }
        expect(rig.app.recoveryBusy, isTrue);
        expect(rig.app.nativePresentationCovered, isTrue);
        expect(commands.last, back ? 'cancelSetupFlow' : 'continueSetupFlow');
        if (!back) {
          advance.complete(frame(revision: 3));
          await tester.pumpAndSettle();
          expect(
            tester.element(find.byType(SetupLockScreen)),
            same(lockElement),
          );
          expect(
            tester.element(find.byType(StepScaffold)),
            same(scaffoldElement),
          );
          expect(
            vaultControl(VaultSemanticIds.setupLockContinue).hitTestable(),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
        terminal.complete(frame(phase: 'cancelled', revision: back ? 2 : 4));
        await tester.pumpAndSettle();
        await launched;
        expect(rig.app.recoveryBusy, isFalse);
        expect(rig.app.setupFlow.active, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
