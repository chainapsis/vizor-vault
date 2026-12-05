import 'support/credential_terminal_fixture.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/visual_capture_helpers.dart' show loadCaptureFonts;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  testWidgets(
    'Home has no bottom tabs and Settings contains wallet protection',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final signer = VaultController(CustodyObservationNative());
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          VaultApp(
            credentialClient: appCredentialClient(),
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.screenHome),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.screenSettings),
          findsNothing,
        );
        expect(find.byType(NavigationBar), findsNothing);
        expect(find.byType(BottomNavigationBar), findsNothing);
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.homeConnectWallet),
        );
        expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.homeConnectWallet),
          200,
        );
        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.actionScanRequest),
          100,
        );
        expect(find.text('Scan request'), findsOneWidget);
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.settingsEntry),
        );
        await tester.pump();
        final homeScrolls = find.byType(Scrollable);
        final homeOffset = homeScrolls.evaluate().isEmpty
            ? null
            : tester.state<ScrollableState>(homeScrolls.first).position.pixels;
        final settings = find.bySemanticsIdentifier(
          VaultSemanticIds.settingsEntry,
        );
        final settingsAction = vaultControl(VaultSemanticIds.settingsEntry)
            .hitTestable();
        expect(settings, findsOneWidget);
        expect(settingsAction, findsOneWidget);
        await tester.tap(settingsAction);
        // The read-only preparation deadline does not schedule animation frames.
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.screenHome),
          findsNothing,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.screenSettings),
          findsOneWidget,
        );
        expect(find.text('Vault'), findsOneWidget);
        expect(find.text('Security'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Show secret passphrase'),
          140,
        );
        expect(find.text('Secret passphrase'), findsNothing);
        expect(find.text('Protected by'), findsNothing);
        await tester.scrollUntilVisible(find.text('About & update guide'), 140);
        expect(find.text('About'), findsOneWidget);
        await tester.tap(
          find.bySemanticsIdentifier(VaultSemanticIds.actionBack),
        );
        await tester.pumpAndSettle();
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(vaultControl(VaultSemanticIds.settingsEntry), findsOneWidget);
        if (homeOffset == null) {
          expect(find.byType(Scrollable), findsNothing);
        } else {
          expect(
            tester
                .state<ScrollableState>(find.byType(Scrollable).first)
                .position
                .pixels,
            closeTo(homeOffset, 1),
          );
        }
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.settingsEntry),
        );
        await tester.pumpAndSettle();
        expect(
          vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(NavigationBar), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'section transitions preserve outgoing page geometry at ${scale}x',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          tester.view.physicalSize = const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final signer = VaultController(CustodyObservationNative());
          addTearDown(signer.dispose);
          await tester.pumpWidget(
            VaultApp(
              credentialClient: appCredentialClient(),
              passphraseService: PassphraseFake(),
              controller: signer,
              vaultService: MemoryVaultService(
                state: VaultState.locked,
                profile: RecoveryProfile.androidStrongBox.wireId,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final home = find.byType(HomeScreen, skipOffstage: false);
          final settings = find.byType(SettingsScreen, skipOffstage: false);
          final homeRect = tester.getRect(home);
          await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
          await tester.pump();
          expect(tester.getRect(home), homeRect);
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.getRect(home), homeRect);
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();

          final settingsRect = tester.getRect(settings);
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          await tester.pump();
          expect(tester.getRect(settings), settingsRect);
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.getRect(settings), settingsRect);
          await tester.pumpAndSettle();
          expect(tester.getRect(home), homeRect);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
