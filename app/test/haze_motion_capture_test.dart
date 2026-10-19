import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/design_tokens.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/vault_entry_transition.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports.take(2)) {
    testWidgets('sample public Home paper reveal at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.resetPadding);
      final signer = SealController(CustodyObservationNative());
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: VaultEntryTransition(
              completionSerial: 1,
              child: MainShell(controller: app),
            ),
          ),
        ),
      );
      await tester.pump();
      var elapsed = 0;
      for (final sample in [
        0,
        400,
        800,
        HazeMotion.paperReveal.inMilliseconds + 16,
      ]) {
        await tester.pump(Duration(milliseconds: sample - elapsed));
        elapsed = sample;
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'haze-paper-$sample',
          viewport: viewport,
          primaryControls: sample < HazeMotion.paperReveal.inMilliseconds
              ? const ['Continue']
              : const ['Scan request'],
          evidence: {
            'sampleMilliseconds': sample,
            'publicHomeFixture': true,
            'persistenceProof': 'separate setup_completion_serial_test',
            'performanceClaim': false,
          },
        );
      }
      expect(find.byKey(const ValueKey('vault-entry-reveal')), findsNothing);
      expect(find.bySemanticsLabel('Scan request'), findsOneWidget);
    });
  }
}
