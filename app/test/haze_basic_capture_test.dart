import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);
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
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: setup ? VaultState.empty : VaultState.locked,
            profile: setup ? null : RecoveryProfile.androidStrongBox.wireId,
          ),
          accountService: RecordingAccountService(),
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
          expect(find.text('Restore wallet').hitTestable(), findsOneWidget);
          await tester.tap(vaultControl(VaultSemanticIds.setupRestore));
          await tester.pumpAndSettle();
          if (scenario != 'gallery-preparation') {
            await tester.pumpAndSettle();
          }
          if (scenario == 'gallery-restore-selection') {
            app.inspectProtection();
            await app.runCapabilityProbe();
            await tester.pumpAndSettle();
            if (viewport.textScale == 2) {
              await tester.scrollUntilVisible(
                vaultControl(VaultSemanticIds.setupRestore),
                240,
              );
              await tester.pumpAndSettle();
            }
            expect(find.text('Restore wallet'), findsOneWidget);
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
      });
    }
  }
}
