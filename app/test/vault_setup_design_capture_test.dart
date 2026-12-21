import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  final viewports =
      const bool.fromEnvironment('VAULT_CAPTURE_393') &&
          !const bool.fromEnvironment('VAULT_CAPTURE_RULES')
      ? remainingScreenViewports.where((viewport) => viewport.size.width == 393)
      : captureViewports;
  for (final viewport in viewports) {
    for (final scene in [
      'preparation',
      'preparation-ios',
      'protection-pending',
      'protection-android',
      'protection-ios',
      'protection-unsupported',
      'protection-details',
      'storage-fault',
      'device-guide',
      'exposure-guide',
    ]) {
      testWidgets('setup $scene ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final native = CustodyObservationNative();
        if (scene.endsWith('ios')) {
          native.platform = 'ios';
          native.profile = 'ios-keychain-device-passcode';
        }
        if (scene == 'protection-unsupported') native.status = 'unsupported';
        if (scene == 'protection-pending') {
          native.onProbe = () => Completer<Map<String, dynamic>>().future;
        }
        final signer = VaultController(native);
        final account = RecordingAccountService();
        final isSetup =
            scene.startsWith('preparation') || scene.startsWith('protection-');
        final vault = MemoryVaultService(
          state: isSetup ? VaultState.empty : VaultState.locked,
          profile: isSetup ? null : 'android-strongbox',
        );
        final app = AppController(
          signer,
          vaultService: vault,

          passphraseService: PassphraseFake(sessions: vault.sessions),
          accountService: account,
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        if (isSetup) {
          await app.begin();
          app.continueSetupIntroduction();
          if (!scene.startsWith('preparation') &&
              scene != 'protection-details') {
            final assessment = app.inspectProtection();
            if (scene != 'protection-pending') await assessment;
          }
        } else if (scene == 'device-guide' || scene == 'exposure-guide') {
          app.openRecoveryGuide(
            topic: scene == 'device-guide'
                ? RecoveryTopic.deviceFault
                : RecoveryTopic.phraseExposure,
          );
        } else if (scene == 'storage-fault') {
          account.onReveal = () => Future.error(const CustodyFault.corrupt());
          app.openAccountReveal();
          app.acknowledgeAccount(true);
          await app.revealAccount();
        }
        final boundary = GlobalKey();
        final theme = buildAppTheme(viewport.brightness).copyWith(
          platform: scene.endsWith('ios')
              ? TargetPlatform.iOS
              : TargetPlatform.android,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme,
              home: ProductShell(controller: app),
            ),
          ),
        );
        if (scene == 'protection-pending') {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        } else {
          if (scene == 'protection-details') {
            // Settle the optional advice, then follow the manual checks before
            // entering Protection; a direct jump now correctly returns to Prepare.
            await tester.pump(const Duration(milliseconds: 1500));
            await checkPhoneThroughPreparation(tester);
            await tester.pump(const Duration(milliseconds: 1500));
          }
          if (scene.startsWith('protection-')) {
            for (var row = 0; row < 3; row++) {
              await tester.pump(const Duration(milliseconds: 420));
            }
          }
          await tester.pumpAndSettle();
        }
        if (scene == 'protection-details') {
          // Readiness presents its check facts on the page.
          // This fixture has no native public observations; all checks stay personal.
          expect(find.text('Vizor Vault checks'), findsNothing);
          expect(find.text('You confirmed'), findsOneWidget);
          expect(find.byType(ConfirmRow), findsNothing);
          expect(find.text('Phone passcode is set'), findsOneWidget);
          expect(find.text('Airplane mode is on'), findsOneWidget);
          expect(find.text('Wi-Fi is off'), findsOneWidget);
          expect(find.text('Bluetooth is off'), findsOneWidget);
          expect(find.text('Location Services is off'), findsOneWidget);
          expect(find.text('Software observation'), findsNothing);
          expect(find.text('Primitive observed'), findsNothing);
        }
        final statusEvidence = <String, Object?>{};
        if (scene == 'protection-ios') {
          expect(find.text('Device passcode'), findsNothing);
        }
        if (scene == 'protection-android') {
          expect(find.text('Secure chip'), findsNothing);
        }
        if (viewport.textScale == 1 &&
            !isSetup &&
            scene != 'protection-details') {
          for (final element in find.byType(Scrollable).evaluate()) {
            final scroll =
                (element as StatefulElement).state as ScrollableState;
            expect(
              scroll.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: '$scene fits without scrolling',
            );
          }
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'setup-$scene',
          viewport: viewport,
          primaryControls: [
            if (scene.startsWith('preparation')) 'Check this phone',
            if (scene == 'protection-android' || scene == 'protection-ios')
              'Create Wallet',
            if (scene == 'protection-unsupported') 'Check again',
            if (scene.startsWith('unlock-')) 'Unlock wallet',
            if (scene == 'device-guide' || scene == 'exposure-guide') 'Back',
          ],
          evidence: {
            'scope': 'production widgets; public synthetic custody outcomes',
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
            'authenticationExecuted': false,
            ...statusEvidence,
          },
        );
        if (scene == 'protection-pending') {
          await tester.pump(const Duration(milliseconds: 900));
        }
      });
    }
  }
}
