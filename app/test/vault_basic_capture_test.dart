import 'support/setup_test_steps.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final viewport in <CaptureViewport>[
    ...captureViewports,
    (
      name: '320-short-200-light',
      size: Size(320, 568),
      textScale: 2,
      brightness: Brightness.light,
    ),
    (
      name: '320-short-200-dark',
      size: Size(320, 568),
      textScale: 2,
      brightness: Brightness.dark,
    ),
  ]) {
    for (final scenario in const [
      'gallery-preparation',
      'gallery-preparation-ready',
      'gallery-restore-selection',
      'gallery-account-consent',
      'gallery-phrase-warning',
      'gallery-recovery-device',
      'gallery-recovery-exposure',
      'gallery-address-ready',
    ]) {
      if (viewport.size.height == 568 &&
          scenario != 'gallery-account-consent' &&
          scenario != 'gallery-phrase-warning') {
        continue;
      }
      testWidgets('$scenario ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        final setup =
            scenario.contains('preparation') ||
            scenario == 'gallery-restore-selection';
        final restorePending = scenario == 'gallery-restore-selection'
            ? Completer<RecoveryOutcome>()
            : null;
        final recovery = restorePending == null
            ? null
            : (RecordingRecoveryService()
                ..onLaunch = () => restorePending.future);
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          recoveryService: recovery,
          vaultService: MemoryVaultService(
            state: setup ? VaultState.empty : VaultState.locked,
            profile: setup ? null : RecoveryProfile.androidStrongBox.wireId,
          ),
          accountService: RecordingAccountService(),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 1500));
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ProductShell(controller: app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (setup) {
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.setupRestore),
          );
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.setupRestore).hitTestable(),
            findsOneWidget,
          );
          await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
          await continueSetupLockThroughUi(tester);
          await tester.pumpAndSettle();
          expect(find.text('Two phones,\none wallet'), findsOneWidget);
          await tester.tap(find.text('Continue'));
          await tester.pumpAndSettle();
          if (scenario == 'gallery-restore-selection') {
            await tester.tap(
              vaultControl(VaultSemanticIds.setupCheckProtection),
            );
            await tester.pumpAndSettle();
            expect(find.text('Prepare this phone'), findsOneWidget);
            // Optional lock advice must finish before confirming its fallback.
            await tester.pump(const Duration(milliseconds: 1500));
            await tester.pumpAndSettle();
            await confirmPreparationChecks(tester);
            final check = vaultControl(VaultSemanticIds.setupCheckProtection);
            await tester.ensureVisible(check);
            await tester.tap(check);
            await tester.pump();
            for (var category = 0; category < 3; category++) {
              await tester.pump(const Duration(milliseconds: 420));
            }
            await tester.pump(const Duration(milliseconds: 1500));
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
            await continueSetupLockThroughUi(tester);
            await tester.pumpAndSettle();
          }
          if (scenario == 'gallery-restore-selection') {
            expect(recovery!.calls, hasLength(1));
            expect(recovery.calls.single.$1, RecoveryMode.restore);
            expect(app.recoveryBusy, isTrue);
            expect(app.nativePresentationCovered, isTrue);
            // Native restore retains the ordinary Lock paint. Its boundary
            // blocks input without changing the controls' enabled appearance.
            final held = tester.widget<SetupLockScreen>(
              find.byType(SetupLockScreen),
            );
            expect(held.onContinue, isNotNull);
            expect(held.onMethodChanged, isNotNull);
            expect(held.onUseBiometricsChanged, isNotNull);
            for (final id in [
              VaultSemanticIds.setupLockContinue,
              VaultSemanticIds.setupLockMethodPin,
              VaultSemanticIds.setupLockMethodPassword,
              VaultSemanticIds.setupLockBiometricsSwitch,
            ]) {
              expect(vaultControl(id).hitTestable(), findsNothing);
            }
            expect(find.text('Restore vault'), findsNothing);
            expect(find.text('Create wallet'), findsNothing);
            for (final element in find.byType(Scrollable).evaluate()) {
              final state =
                  (element as StatefulElement).state as ScrollableState;
              state.position.jumpTo(0);
            }
            await tester.pumpAndSettle();
          }
        } else {
          switch (scenario) {
            case 'gallery-account-consent':
              app.openAccountReveal();
            case 'gallery-phrase-warning':
              app.openPhraseView();
            case 'gallery-recovery-device':
              app.openRecoveryGuide();
            case 'gallery-recovery-exposure':
              app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
            case 'gallery-address-ready':
              app.openAddressCheck();
          }
          await tester.pumpAndSettle();
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: scenario,
          viewport: viewport,
          primaryControls: const [],
          evidence: const {
            'renderPath':
                'production ProductShell with public synthetic custody',
            'nativeAuthenticationExecuted': false,
            'secretEntryExecuted': false,
            'capturePosition': 'initial viewport',
          },
        );
        if (restorePending != null) {
          restorePending.complete(RecoveryOutcome.cancelled);
          await tester.pumpAndSettle();
          expect(app.recoveryPresentationCovered, isFalse);
          expect(app.stage, AppStage.protection);
        }
      });
    }
  }
}
