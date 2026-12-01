import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/qr_auto_close_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/vault_semantic_finders.dart';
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

final class _Preference implements QrAutoCloseClient {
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

final class _UnavailablePreference implements QrAutoCloseClient {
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

final class _Names implements AccountDisplayNameClient {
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
        final control = vaultControl(VaultSemanticIds.settingsQrAutoClose);
        await tester.scrollUntilVisible(control, 180);
        await tester.ensureVisible(control);
        await tester.pump(const Duration(milliseconds: 300));
        final semantics = tester.widget<Semantics>(control).properties;
        expect(semantics.toggled, enabled);
        expect(semantics.onTap, isNotNull);
        final toggle = vaultControlDescendant<Switch>(
          VaultSemanticIds.settingsQrAutoClose,
        );
        final controlWidget = tester.widget<Switch>(toggle);
        expect(controlWidget.value, enabled);
        expect(controlWidget.onChanged, isNotNull);
        final colors = tester.element(control).colors;
        expect(controlWidget.activeTrackColor, colors.ok);
        expect(tester.getSize(toggle).width, greaterThanOrEqualTo(44));
        expect(find.text('Applies to new QR exchanges.'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'qr-auto-close-${enabled ? 'on' : 'off'}',
          viewport: viewport,
          primaryControls: const ['Auto-close QR screens'],
          evidence: {
            'enabled': enabled,
            'authentication': 'synthetic service only',
          },
          devicePixelRatio: 3,
        );

        // Exercise the subtitle supplied by ProductShell on both layout branches.
        bool qrRowHasFocus() {
          final focus = FocusManager.instance.primaryFocus?.context;
          if (focus == null) return false;
          final target = tester.element(control);
          if (identical(focus, target)) return true;
          var inside = false;
          focus.visitAncestorElements((ancestor) {
            inside = identical(ancestor, target);
            return !inside;
          });
          return inside;
        }

        for (var tab = 0; tab < 32 && !qrRowHasFocus(); tab++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(qrRowHasFocus(), isTrue);
        await tester.pump(const Duration(milliseconds: 160));
        final caption = tester.renderObject<RenderParagraph>(
          find.text('Applies to new QR exchanges.'),
        );
        final ink = (caption.text as TextSpan).style!.color!;
        final focusGround = tester.element(control).colors.surface;
        final a = ink.computeLuminance();
        final b = focusGround.computeLuminance();
        final ratio = a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
        expect(ratio, greaterThanOrEqualTo(4.5));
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

      final control = vaultControl(VaultSemanticIds.settingsQrAutoClose);
      await tester.scrollUntilVisible(control, 180);
      final tile = tester.widget<Semantics>(control).properties;
      expect(tile.toggled, isFalse);
      expect(tile.enabled, isFalse);
      expect(tile.onTap, isNull);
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
      final control = vaultControl(VaultSemanticIds.settingsQrAutoClose);
      await tester.scrollUntilVisible(control, 180);
      await tester.ensureVisible(control);
      await tester.tap(control);
      await tester.pump(const Duration(milliseconds: 300));
      expect(preference.enabled, isTrue);
      expect(tester.widget<Semantics>(control).properties.toggled, isTrue);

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
