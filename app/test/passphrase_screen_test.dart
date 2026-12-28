import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/home/widgets/home_presentation.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  // Vault and passphrase fixtures share the native session stream; UI expectations stay unchanged.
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
          sessions: native.sessions,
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
      final entry = vaultControl(VaultSemanticIds.passphraseEntry);
      await tester.ensureVisible(entry);
      expect(
        find.descendant(of: entry, matching: find.text('Passphrase account')),
        findsOneWidget,
      );
      expect(find.text('Hidden vault'), findsNothing);
      app.onLifecycle(AppLifecycleState.paused);
      native.selected = WalletContextKind.base;
      app.onLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Passphrase account'), findsOneWidget);
      expect(
        find.descendant(of: entry, matching: find.text('Open')),
        findsNothing,
      );
      expect(find.text('Close hidden vault'), findsNothing);
      expect(find.text('Hidden vault opened.'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final viewport in captureViewports) {
    testWidgets('unavailable wallet Home ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport);
      final native = PassphraseFake()..selected = WalletContextKind.unavailable;
      final vault = MemoryVaultService(
        sessions: native.sessions,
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
      expect(find.text('Check this vault'), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsNothing);
      expect(find.byType(HomeAccessPanel), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.settingsRecheck).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Scan request'), findsNothing);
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
      expect(find.text('Check this vault'), findsNothing);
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
              sessions: native.sessions,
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
          const label = 'Passphrase account';
          final control = vaultControl(VaultSemanticIds.passphraseEntry);
          await Scrollable.ensureVisible(
            tester.element(control),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          expect(find.text(label).hitTestable(), findsOneWidget);
          expect(find.byType(EditableText), findsNothing);
          expect(app.hasPassphraseWallet, derived);
          final semantics = tester.getSemantics(control);
          expect(semantics.label, label);
          expect(semantics.value, isEmpty);
          expect(semantics.hint, isEmpty);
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
          await tester.tap(control);
          await tester.pumpAndSettle();
          if (derived) {
            expect(find.text('Return'), findsOneWidget);
            await tester.tap(find.text('Return'));
            await tester.pumpAndSettle();
            expect(find.byType(EditableText), findsNothing);
            expect(find.byType(BottomSheet), findsNothing);
            expect(find.text('Close now'), findsNothing);
            expect(find.byType(SettingsScreen), findsOneWidget);
            expect(app.hasPassphraseWallet, isFalse);
          }
          expect(derived ? native.closures.length : native.launches.length, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
