import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'Security removes stale opening feedback after native background close',
    (tester) async {
      final native = PassphraseFake();
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        passphraseService: native,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        accountService: RecordingAccountService(),
        addressService: RecordingAddressService(),
        sharedSpendService: RecordingSharedSpendService(),
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();
      await app.openPassphraseWallet();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: app,
              builder: (_, _) => SettingsScreen(controller: app),
            ),
          ),
        ),
      );
      await tester.scrollUntilVisible(
        find.text('Passphrase wallet opened.'),
        150,
      );
      expect(find.text('Passphrase wallet opened.'), findsOneWidget);
      app.onLifecycle(AppLifecycleState.paused);
      native.selected = WalletContextKind.base;
      app.onLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Open a passphrase wallet'), findsOneWidget);
      expect(find.text('Close passphrase wallet'), findsNothing);
      expect(find.text('Passphrase wallet opened.'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final viewport in captureViewports) {
    testWidgets('unavailable wallet Home ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport);
      final native = PassphraseFake()..selected = WalletContextKind.unavailable;
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        passphraseService: native,
        vaultService: vault,
        accountService: RecordingAccountService(),
        addressService: RecordingAddressService(),
        sharedSpendService: RecordingSharedSpendService(),
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(viewport.brightness),
          home: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              body: ListenableBuilder(
                listenable: app,
                builder: (_, _) => HomeScreen(controller: app),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Check this wallet'), findsOneWidget);
      expect(find.byType(HomeDialButton), findsNothing);
      expect(find.byType(HomeAccessPanel), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.settingsRecheck).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Scan Request'), findsNothing);
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.settingsRecheck),
      );
      await tester.pumpAndSettle();
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'passphrase-unavailable-home',
        viewport: viewport,
        primaryControls: const ['Check wallet'],
        evidence: const {
          'noBaseFallback': true,
          'contextAuthority': 'fake-native',
        },
      );
      native.selected = WalletContextKind.base;
      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.pumpAndSettle();
      expect(app.hasViewingContext, isTrue);
      expect(find.text('Check this wallet'), findsNothing);
      expect(vault.authenticatedInspections, 1);
    });
    for (final derived in [false, true]) {
      testWidgets(
        'passphrase Security entry ${viewport.name} derived=$derived',
        (tester) async {
          configureCaptureViewport(tester, viewport);
          final native = PassphraseFake()
            ..selected = derived
                ? WalletContextKind.passphrase
                : WalletContextKind.base;
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            passphraseService: native,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            accountService: RecordingAccountService(),
            addressService: RecordingAddressService(),
            sharedSpendService: RecordingSharedSpendService(),
          );
          addTearDown(app.dispose);
          addTearDown(signer.dispose);
          await app.refreshInventory();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              home: RepaintBoundary(
                key: boundary,
                child: Scaffold(body: SettingsScreen(controller: app)),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final label = derived
              ? 'Close passphrase wallet'
              : 'Open a passphrase wallet';
          await tester.scrollUntilVisible(find.text(label), 150);
          await tester.ensureVisible(
            vaultControl(
              derived
                  ? VaultSemanticIds.passphraseClose
                  : VaultSemanticIds.passphraseEntry,
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(label).hitTestable(), findsOneWidget);
          expect(find.byType(EditableText), findsNothing);
          expect(app.hasPassphraseWallet, derived);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'passphrase-security-${derived ? 'derived' : 'base'}',
            viewport: viewport,
            primaryControls: [label],
            evidence: const {
              'nativeTextInputOnly': true,
              'contextAuthority': 'fake-native',
            },
          );
          await tester.tap(
            vaultControl(
              derived
                  ? VaultSemanticIds.passphraseClose
                  : VaultSemanticIds.passphraseEntry,
            ),
          );
          await tester.pumpAndSettle();
          expect(derived ? native.closures.length : native.launches.length, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
