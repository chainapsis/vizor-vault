import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_ready_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  test('Ready follows opened-store proof and enters Home exactly once without another read', () async {
    final rig = RetirementRig()..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await rig.app.inspectProtection();
    rig.recovery.onLaunch = () async {
      rig.vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      return RecoveryOutcome.completed;
    };
    await rig.app.launchRecovery(RecoveryMode.create);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.walletEntryState, WalletEntryState.opened);
    expect(rig.app.setupReadyPending, isTrue);
    expect(rig.app.setupCompletionSerial, 0);
    expect(rig.app.recoveryMessage, isNull);
    final reads = rig.vault.inspections,
        authenticated = rig.vault.authenticatedInspections;
    rig.app.openCompletedVault();
    expect(rig.app.setupReadyPending, isFalse);
    expect(rig.app.setupCompletionSerial, 1);
    expect(rig.app.setupCompletedFirstWallet, isTrue);
    expect(rig.vault.inspections, reads);
    expect(rig.vault.authenticatedInspections, authenticated);
    rig.app.openCompletedVault();
    expect(rig.app.setupCompletionSerial, 1);
  });
  for (final viewport in captureViewports) {
    testWidgets('Ready has no Back or old completion notice ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(viewport.brightness),
          home: VaultReadyScreen(onOpen: () => opened++),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsNothing);
      expect(find.text('Vault is ready'), findsOneWidget);
      expect(
        find.text('Leave airplane mode on. Vault never needs a connection.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Your keys stay on this phone. Keep your written backup somewhere safe.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Vault setup completed. Keep your recovery backup safe.'),
        findsNothing,
      );
      if (viewport.textScale == 1) {
        expect(find.text('Open my vault').hitTestable(), findsOneWidget);
      }
      await tester.ensureVisible(find.text('Open my vault'));
      await tester.tap(find.text('Open my vault'));
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
