import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/retirement_fakes.dart';
import 'support/passphrase_fakes.dart';

const _surfaceViewports = <CaptureViewport>[
  (
    name: '375x812-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375x812-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320x568-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320x568-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final class _Preference implements QrAutoCloseService {
  _Preference(this.enabled, {this.outcome = QrAutoCloseOutcome.committed});
  bool enabled;
  final QrAutoCloseOutcome outcome;
  int revision = 0;
  @override
  Future<QrAutoClosePreference> read() async => QrAutoClosePreference(
    enabled: enabled,
    revision: revision,
    retryRequired: false,
  );
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    if (outcome == QrAutoCloseOutcome.committed) this.enabled = enabled;
    revision++;
    return QrAutoCloseResult(await read(), outcome);
  }

  @override
  Future<void> cancel(String id) async {}
}

final class _UnavailablePreference implements QrAutoCloseService {
  @override
  Future<QrAutoClosePreference> read() async =>
      throw const NativeFailure('qr_preference_unavailable');

  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async => throw const NativeFailure('qr_preference_unavailable');

  @override
  Future<void> cancel(String id) async {}
}

final class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async => null;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

void main() {
  setUpAll(loadCaptureFonts);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.keplr.vizor.vault/native'),
          (call) async {
            if (call.method == 'appVersion') {
              return {
                'version': 1,
                'name': '0.1.0',
                'build': '1',
                'supportedNetworkUpgrade': 'public upgrade',
              };
            }
            throw MissingPluginException();
          },
        ),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.keplr.vizor.vault/native'),
          null,
        ),
  );
  for (final viewport in _surfaceViewports) {
    for (final enabled in [false, true]) {
      testWidgets('QR settings ${enabled ? 'on' : 'off'} ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final signer = VaultController(CustodyObservationNative());
        final preference = _Preference(enabled);
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          networkService: RemovalNetworkService(),
          passphraseService: PassphraseFake(),
          qrAutoCloseService: preference,
          accountDisplayNameStore: _Names(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        await app.qrAutoClose.load();
        app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        final theme = buildAppTheme(viewport.brightness);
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
        await tester.pump(const Duration(milliseconds: 300));
        final control = find.byKey(const ValueKey('qr-auto-close-switch'));
        await tester.scrollUntilVisible(control, 180);
        await tester.ensureVisible(control);
        await tester.pump(const Duration(milliseconds: 300));
        if (viewport.textScale == 1) {
          final tile = tester.widget<VaultToggleTile>(control);
          expect(tile.value, enabled);
          expect(tile.onChanged, isNotNull);
          final toggle = find.descendant(
            of: control,
            matching: find.byType(VaultToggle),
          );
          final track = tester.widget<DecoratedBox>(
            find.descendant(
              of: toggle,
              matching: find.byKey(const ValueKey('settings-toggle-track')),
            ),
          );
          final thumb = tester.widget<Container>(
            find.descendant(
              of: toggle,
              matching: find.byKey(const ValueKey('settings-toggle-thumb')),
            ),
          );
          expect(
            (thumb.decoration! as BoxDecoration).color,
            AppColors.toggleThumb,
          );
          expect(
            (track.decoration as BoxDecoration).color,
            enabled
                ? (viewport.brightness == Brightness.dark
                      ? AppColors.darkSeal
                      : AppColors.accent)
                : (viewport.brightness == Brightness.dark
                      ? AppColors.darkOffTrack
                      : AppColors.lightRaised),
          );
        } else {
          final tile = tester.widget<Semantics>(control);
          expect(tile.properties.toggled, enabled);
          expect(tile.properties.onTap, isNotNull);
        }
        expect(find.text('Applies to new QR exchanges.'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'qr-auto-close-${enabled ? 'on' : 'off'}',
          viewport: viewport,
          primaryControls: const ['Close QR screens automatically'],
          evidence: {
            'enabled': enabled,
            'authentication': 'synthetic service only',
          },
          devicePixelRatio: 3,
        );
      });
    }
  }

  testWidgets(
    'unknown automatic-closing state is disabled with unchecked guidance',
    (tester) async {
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        networkService: RemovalNetworkService(),
        passphraseService: PassphraseFake(),
        qrAutoCloseService: _UnavailablePreference(),
        accountDisplayNameStore: _Names(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      await app.qrAutoClose.load();
      app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );

      final control = find.byKey(const ValueKey('qr-auto-close-switch'));
      await tester.scrollUntilVisible(control, 180);
      final tile = tester.widget<VaultToggleTile>(control);
      expect(tile.value, isFalse);
      expect(tile.onChanged, isNull);
      expect(
        find.text('The setting could not be checked. Try again.'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.settingsRecheck),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a denied preference write retains authoritative state without OS guidance',
    (tester) async {
      final signer = VaultController(CustodyObservationNative());
      final preference = _Preference(true, outcome: QrAutoCloseOutcome.denied);
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        networkService: RemovalNetworkService(),
        passphraseService: PassphraseFake(),
        qrAutoCloseService: preference,
        accountDisplayNameStore: _Names(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      await app.qrAutoClose.load();
      app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      final control = find.byKey(const ValueKey('qr-auto-close-switch'));
      await tester.scrollUntilVisible(control, 180);
      await tester.tap(control);
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('Use your screen lock to turn automatic closing off.'),
        findsNothing,
      );
      expect(
        find.text('Unlock your phone to turn automatic closing off.'),
        findsNothing,
      );
    },
  );
}
