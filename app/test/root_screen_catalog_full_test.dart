// Current capacity actors; capture only, no production routes or changes.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/setup_test_steps.dart';

void main() {
  if (!const bool.fromEnvironment('VAULT_CAPTURE_RULES')) return;
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    for (final afterTransfer in [false, true]) {
      testWidgets(
        'actual wallet full route afterTransfer=$afterTransfer ${viewport.name}',
        (tester) async {
          configureCaptureViewport(
            tester,
            viewport,
            safeArea: true,
            devicePixelRatio: 3,
          );
          final rig = RetirementRig();
          addTearDown(rig.dispose);
          await rig.app.refreshInventory();
          await rig.app.addWallet();
          if (afterTransfer) {
            rig.recovery.onLaunch = () async => RecoveryOutcome.capacityReached;
            await restoreThroughPreparation(rig.app);
          } else {
            rig.vault.capacityReachedValue = true;
            await rig.app.beginRestore();
          }
          expect(rig.app.stage, AppStage.walletFull);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: ProductShell(controller: rig.app),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('How Vizor Vault works'), findsNothing);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: afterTransfer
                ? 'wallet-full-after-transfer'
                : 'wallet-full-precheck',
            viewport: viewport,
            primaryControls: const [],
            devicePixelRatio: 3,
            evidence: {
              'appStage': rig.app.stage.name,
              'entryState': rig.app.walletEntryState.name,
              'renderingDartFile': 'app/lib/ui/multi_wallet_screen.dart',
              'renderPath': 'ProductShell -> WalletFullScreen through current capacity contract',
              'publicFixtureOnly': true,
            },
          );
        },
      );
    }
  }
}
