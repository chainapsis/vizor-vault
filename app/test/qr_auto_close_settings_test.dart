import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/retirement_fakes.dart';
import 'support/passphrase_fakes.dart';

final class _Preference implements QrAutoCloseService {
  _Preference(this.enabled);
  bool enabled;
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
    this.enabled = enabled;
    revision++;
    return QrAutoCloseResult(await read(), QrAutoCloseOutcome.committed);
  }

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
          const MethodChannel('com.chainapsis.seal/native'),
          (call) async {
            if (call.method == 'appVersion') {
              return {'version': 1, 'name': '0.1.0', 'build': '1'};
            }
            throw MissingPluginException();
          },
        ),
  );
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.chainapsis.seal/native'),
          null,
        ),
  );
  for (final viewport in captureViewports) {
    for (final enabled in [false, true]) {
      testWidgets('QR settings ${enabled ? 'on' : 'off'} ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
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
        app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ProductShell(controller: app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final control = find.byKey(const ValueKey('qr-auto-close-switch'));
        await tester.scrollUntilVisible(control, 180);
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        if (viewport.textScale == 1) {
          final tile = tester.widget<SwitchListTile>(control);
          expect(tile.value, enabled);
          expect(tile.onChanged, isNotNull);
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
        );
      });
    }
  }
}
