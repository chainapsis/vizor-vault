// Capture-only wrapper of existing production sheets and public test adapters.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

class _Appearance implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.light;
  @override
  Future<void> write(AppAppearance appearance) async {}
}

class _Qr implements QrAutoCloseService {
  @override
  Future<QrAutoClosePreference> read() async => const QrAutoClosePreference(
    enabled: false,
    revision: 1,
    retryRequired: false,
  );
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) => throw UnsupportedError('Catalog does not change QR policy');
}

void main() {
  if (!const bool.fromEnvironment('VAULT_CAPTURE_RULES')) return;
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    for (final (name, identifier) in [
      ('theme', VaultSemanticIds.settingsTheme),
      ('name', VaultSemanticIds.settingsName),
      ('profile-image', VaultSemanticIds.settingsProfileImage),
      ('network', VaultSemanticIds.settingsNetwork),
      ('protection-details', VaultSemanticIds.settingsProtectionDetails),
    ]) {
      testWidgets('current production sheet $name ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          networkService: RemovalNetworkService(),
          qrAutoCloseService: _Qr(),
          accountDisplayNameStore: _Names(),
          accountAvatarStore: MemoryAvatarStore()
            ..stored = AccountAvatar.profile06,
        );
        final appearance = AppAppearanceController(_Appearance());
        addTearDown(() {
          app.dispose();
          signer.dispose();
          appearance.dispose();
        });
        await app.refreshInventory();
        await app.runCapabilityProbe();
        await appearance.load();
        app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: AppAppearanceScope(
              controller: appearance,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: ProductShell(controller: app),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final row = vaultControl(identifier);
        if (row.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            row,
            220,
            scrollable: find.descendant(
              of: find.byKey(const PageStorageKey('vault-settings-scroll')),
              matching: find.byType(Scrollable),
            ),
          );
        }
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        Future<void> shot(String suffix) => captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'sheet-$name$suffix',
          viewport: viewport,
          primaryControls: const [],
          devicePixelRatio: 3,
          evidence: {
            'renderingDartFile': 'app/lib/ui/product_shell.dart',
            'renderPath': 'current Settings action and production sheet',
            'publicFixtureOnly': true,
          },
        );
        await shot('');
        final positions = find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(Scrollable),
            )
            .evaluate()
            .map((e) => (e as StatefulElement).state)
            .whereType<ScrollableState>()
            .map((s) => s.position)
            .where(
              (p) =>
                  axisDirectionToAxis(p.axisDirection) == Axis.vertical &&
                  p.maxScrollExtent > 1,
            )
            .toList();
        if (positions.isNotEmpty) {
          positions.sort(
            (a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent),
          );
          positions.first.jumpTo(positions.first.maxScrollExtent);
          await tester.pumpAndSettle();
          await shot('-bottom');
        }
      });
    }
  }
}
