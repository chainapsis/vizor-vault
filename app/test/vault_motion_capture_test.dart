import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/navigation/vault_entry_transition.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports.take(2)) {
    testWidgets('sample public Home paper reveal at ${viewport.name}', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      configureCaptureViewport(tester, viewport);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.resetPadding);
      final signer = VaultController(CustodyObservationNative());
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
        VaultMotion.paperReveal.inMilliseconds + 16,
      ]) {
        await tester.pump(Duration(milliseconds: sample - elapsed));
        elapsed = sample;
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'vault-paper-$sample',
          viewport: viewport,
          primaryControls: sample < VaultMotion.paperReveal.inMilliseconds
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
