import 'support/credential_terminal_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_outcome.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

const _captureMessage =
    "The PIN or password screen didn’t open because screen recording or mirroring is active. Turn it off, then try again.";

const _screenshotMessage =
    'The PIN or password screen closed because a screenshot was taken. Delete the screenshot, then try again.';

const _locked = <String, Object>{
  'version': 1,
  'state': 'locked',
  'profile': 'ios-keychain-device-passcode',
  'recoveryEligible': true,
};
const _diagnostic = <String, Object>{
  'version': 1,
  'phase': 'inventory',
  'reason': 'native',
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger = binding.defaultBinaryMessenger;
  setUpAll(loadCaptureFonts);
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  for (final (code, kind, title) in [
    (
      'custodyMissing',
      CustodyFaultKind.missing,
      'Protected storage is missing',
    ),
    (
      'custodyCorrupt',
      CustodyFaultKind.corrupt,
      "Your wallet data didn't pass its check",
    ),
  ]) {
    testWidgets('unlock keeps $code after a later locked inventory', (
      tester,
    ) async {
      final client = PlatformCredentialOperationClient();
      final credentials = CredentialRouteController(client);
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        credentialOperations: credentials,
        passphraseService: PassphraseFake(),
      );
      const secret = MethodChannel(credentialChannelName);
      addTearDown(() {
        messenger.setMockMethodCallHandler(secret, null);
        app.dispose();
        signer.dispose();
        credentials.dispose();
        client.dispose();
      });
      var observations = 0;
      var inspections = 0;
      late String operation;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'networkState':
            return {'version': 1, 'network': 2, 'epoch': 2};
          case 'vaultInventory':
            observations++;
            return _locked;
          case 'vaultInspect':
            inspections++;
            operation = (call.arguments as Map)['operation'] as String;
            return {
              'version': 1,
              'operation': operation,
              'next': 'needCredential',
              'purpose': 'unlock',
              'method': 'pin',
              'remainingDelayMs': 0,
              'token': Uint8List.fromList(List.filled(32, 1)),
              'feedback': 'none',
            };
          default:
            throw StateError('Unexpected native command ${call.method}');
        }
      });
      final commands = <String>[];
      messenger.setMockMethodCallHandler(secret, (call) async {
        commands.add(call.method);
        expect((call.arguments as Map)['operation'], operation);
        return {
          'version': 1,
          'operation': operation,
          'next': 'failed',
          'code': code,
        };
      });
      final entry = app.refreshInventory();
      await tester.pump();
      expect(credentials.inputEnabled, isTrue);
      await credentials.submit(
        SecretPayload.pin(Uint8List.fromList([48, 49, 50, 51, 52, 53])),
      );
      await entry;
      expect(app.custodyFault?.kind, kind);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.canInspect, isFalse);
      expect(app.canOpenRecoveryGuide, isTrue);
      await app.refreshInventory();
      expect(observations, 2);
      expect(app.inventory?.state, VaultState.locked);
      expect(app.custodyFault?.kind, kind);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.walletEntryState, WalletEntryState.closed);
      expect(app.hasViewingContext, isFalse);
      expect(inspections, 1);
      expect(commands, ['verify']);
      expect(credentials.frame, isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.text(ScreenCopy.enterWalletPasscode), findsNothing);
    });
  }

  test(
    'the pad entry retains capture refusal and its strict diagnostic',
    () async {
      mockCredentialMethods(messenger, channel, (call) async {
        expect(call.method, 'vaultInspect');
        expect(call.arguments, {'version': 2});
        throw PlatformException(
          code: 'vault_screen_capture_active',
          details: _diagnostic,
        );
      });
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).inspect(),
        throwsA(
          isA<NativeFailure>()
              .having(
                (failure) => failure.code,
                'code',
                'vault_screen_capture_active',
              )
              .having(
                (failure) => failure.diagnostic?.reason,
                'diagnostic',
                'native',
              ),
        ),
      );
    },
  );

  for (final code in [
    'vault_screen_capture_active',
    'vault_screenshot_taken',
    'vault_invalid_input',
  ]) {
    test(
      'settings preserves $code without admitting it for passive inventory',
      () {
        final failure = NativeFailureInfo.fromPlatform(
          PlatformException(code: code),
          NativeOperation.passphrase,
        );
        expect(failure.code, code);
        expect(
          NativeFailureInfo(failure).terminalFor(NativeOperation.inventory),
          isFalse,
        );
      },
    );
  }

  test(
    'capture is not a new generic terminal or passive inventory outcome',
    () async {
      mockCredentialMethods(messenger, channel, (call) async {
        expect(call.method, 'vaultInventory');
        throw PlatformException(
          code: 'vault_screen_capture_active',
          details: _diagnostic,
        );
      });
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).inventory(),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'passive code',
            'vault_inventory_unavailable',
          ),
        ),
      );
      expect(
        NativeFailureInfo(const NativeFailure('vault_screen_capture_active'))
            .terminalFor(NativeOperation.inventory),
        isFalse,
      );
    },
  );

  for (final code in [
    'vault_inactive',
    'vault_busy',
    'vault_storage',
    'vault_unavailable',
    'unknown_pad_failure',
  ]) {
    test(
      'other entry refusal keeps its existing channel contract: $code',
      () async {
        mockCredentialMethods(messenger, channel, (call) async {
          throw PlatformException(code: code);
        });
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).inspect(),
          throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              code == 'unknown_pad_failure'
                  ? 'vault_inventory_unavailable'
                  : code,
            ),
          ),
        );
      },
    );
  }

  test(
    'the pad entry retains screenshot refusal separately from capture',
    () async {
      mockCredentialMethods(messenger, channel, (call) async {
        throw PlatformException(
          code: 'vault_screenshot_taken',
          details: _diagnostic,
        );
      });
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).inspect(),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'vault_screenshot_taken',
          ),
        ),
      );
    },
  );

  test('screenshot copy never describes recording or mirroring', () {
    for (final text in [
      ModelCopy.passcodeScreenshotTaken,
      ScreenCopy.screenshotTaken,
      AppCopy.message(AppMessage.recoveryScreenshotTaken),
      AppCopy.message(AppMessage.phraseScreenshotTaken),
    ]) {
      expect(text, contains('creenshot'));
      expect(text, isNot(contains('recording')));
      expect(text, isNot(contains('mirroring')));
    }
  });

  test('existing recovery words capture copy is separate and unchanged', () {
    expect(
      AppCopy.message(AppMessage.recoveryScreenCaptureActive),
      'Your secret passphrase was hidden because screen recording or mirroring is active. Turn it off, then try again.',
    );
    expect(
      AppCopy.message(AppMessage.recoveryScreenCaptureActive),
      isNot(_captureMessage),
    );
  });

  test('generic credential prompt names both supported methods', () {
    expect(
      ScreenCopy.enterWalletPasscode,
      'Enter this vault’s PIN or password',
    );
  });

  for (final (code, viewport) in [
    for (final viewport in captureViewports)
      ('vault_screen_capture_active', viewport),
    ('vault_screenshot_taken', captureViewports[1]),
    ('vault_inactive', captureViewports[1]),
    ('vault_inventory_unavailable', captureViewports[1]),
    ('vault_storage', captureViewports[1]),
  ]) {
    testWidgets(
      'cold entry preserves refusal and wallet state: $code / ${viewport.name}',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        configureCaptureViewport(tester, viewport, safeArea: true);
        final calls = <String>[];
        mockCredentialMethods(messenger, channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'networkState':
              return {'version': 1, 'network': 2, 'epoch': 2};
            case 'vaultInventory':
              return Map<String, Object>.of(_locked);
            case 'vaultInspect':
              throw PlatformException(
                code: code,
                details: code == 'vault_inactive'
                    ? {..._diagnostic, 'reason': 'inactive'}
                    : _diagnostic,
              );
            case 'appVersion':
              return {
                'version': 1,
                'name': '0.1.0',
                'build': 'public-test',
                'supportedNetworkUpgrade': 'NU6.3, NU7',
              };
            default:
              throw StateError('Unexpected native command: ${call.method}');
          }
        });
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ),
          passphraseService: PassphraseFake(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              debugShowCheckedModeBanner: false,
              home: ListenableBuilder(
                listenable: app,
                builder: (_, _) => ProductShell(controller: app),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (code == 'vault_screen_capture_active') {
          expect(find.text(_captureMessage), findsOneWidget);
          expect(find.text('Storage could not be checked'), findsNothing);
          expect(
            find.text(ScreenCopy.screenRecordingOrMirroringIsOn),
            findsOneWidget,
          );
          expect(app.storageProblem.entryInspectionCode, code);
          expect(
            app.storageProblem.entryInspectionDiagnostic?.reason,
            'native',
          );
          expect(app.storageProblem.requiresRestart, isFalse);
          expect(find.text('Check again'), findsOneWidget);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'passcode-capture-refusal',
            viewport: viewport,
            primaryControls: const ['Check again'],
          );
        } else if (code == 'vault_screenshot_taken') {
          expect(find.text(_screenshotMessage), findsOneWidget);
          expect(find.text(ScreenCopy.screenshotTaken), findsOneWidget);
          expect(find.text(_captureMessage), findsNothing);
          expect(
            find.text(ScreenCopy.screenRecordingOrMirroringIsOn),
            findsNothing,
          );
          expect(app.storageProblem.entryInspectionCode, code);
          expect(app.storageProblem.requiresRestart, isFalse);
          expect(find.text('Check again'), findsOneWidget);
        } else if (code == 'vault_inactive') {
          expect(find.text(ScreenCopy.enterWalletPasscode), findsOneWidget);
          expect(
            find.text('Return to this app and check wallet access again.'),
            findsOneWidget,
          );
          expect(find.text(_captureMessage), findsNothing);
          expect(find.text('Check again'), findsOneWidget);
          expect(app.storageProblem.entryInspectionCode, code);
          expect(
            app.storageProblem.entryInspectionDiagnostic?.reason,
            'inactive',
          );
          expect(app.storageProblem.requiresRestart, isFalse);
        } else {
          expect(find.text('Storage could not be checked'), findsOneWidget);
          expect(find.text(_captureMessage), findsNothing);
          expect(app.storageProblem.requiresRestart, code == 'vault_storage');
        }
        expect(app.stage, AppStage.storageBlocked);
        expect(app.inventory!.state, VaultState.locked);
        expect(app.inventory!.profile, _locked['profile']);
        expect(app.inventory!.recoveryEligible, isTrue);
        expect(app.walletEntryState, WalletEntryState.closed);
        expect(app.canManageWallet, isFalse);
        expect(app.hasViewingContext, isFalse);
        expect(calls, ['networkState', 'vaultInventory', 'vaultInspect']);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test(
    'an unrelated later storage problem is not labelled as capture refusal',
    () {
      const problem = VaultProblem.observation(
        VaultProblemKind.unavailable,
        entryInspectionCode: 'vault_screen_capture_active',
        inspectionCode: VaultInspectionCode.channelStorage,
      );
      expect(problem.title, 'Storage could not be checked');
      expect(
        problem.description,
        'Close this app completely, then reopen it to check your wallet.',
      );
    },
  );
}
