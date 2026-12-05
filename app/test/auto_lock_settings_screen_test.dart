import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/settings/native/auto_lock_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

final class _Preference implements AutoLockClient {
  AutoLockDelay value = AutoLockDelay.thirtySeconds;
  Future<AutoLockDelay> Function(AutoLockDelay)? onSet;
  @override
  Future<AutoLockDelay> read() async => value;
  @override
  Future<AutoLockDelay> set(AutoLockDelay delay) async =>
      onSet == null ? value = delay : await onSet!(delay);
}

void main() {
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final large in [false, true]) {
      testWidgets(
        'Auto-lock choices follow native readback $brightness large=$large',
        (tester) async {
          final viewport = (
            name: large
                ? '320x568-200-${brightness.name}'
                : '375x812-${brightness.name}',
            size: large ? const Size(320, 568) : const Size(375, 812),
            textScale: large ? 2.0 : 1.0,
            brightness: brightness,
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
          final signer = VaultController(CustodyObservationNative());
          final preference = _Preference();
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            networkService: RemovalNetworkService(),
            passphraseService: PassphraseFake(),
            autoLockService: preference,
          );
          addTearDown(() {
            app.dispose();
            signer.dispose();
          });
          await app.refreshInventory();
          await app.autoLock.load();
          app.selectSection(AppSection.settings);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                theme: buildAppTheme(brightness),
                home: ProductShell(controller: app),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 400));
          final row = vaultControl(VaultSemanticIds.settingsAutoLock);
          await tester.scrollUntilVisible(row, 180);
          await tester.ensureVisible(row);
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.getRect(row).height, greaterThanOrEqualTo(44));
          if (!large && brightness == Brightness.light) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'auto-lock-settings-row',
              viewport: viewport,
              primaryControls: const ['Auto-lock'],
              evidence: const {
                'surface': 'host widget, public native preference fixture',
              },
            );
          }
          await tester.tap(row);
          await tester.pump(const Duration(milliseconds: 500));
          final immediate = vaultControl(
            'vault.settings.auto_lock.immediately',
          );
          await tester.ensureVisible(immediate);
          await tester.pump();
          expect(find.text('After 30 seconds'), findsWidgets);
          expect(
            find.text(
              'Locking this phone always locks Vizor Vault immediately. Secret input clears as soon as you leave the app.',
            ),
            findsOneWidget,
          );
          if (!large && brightness == Brightness.light) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'auto-lock-options',
              viewport: viewport,
              primaryControls: const [
                'Immediately',
                'After 30 seconds',
                'After 1 minute',
              ],
              evidence: const {'surface': 'host widget, default readback=30s'},
            );
          }
          final result = Completer<AutoLockDelay>();
          preference.onSet = (_) => result.future;
          await tester.tap(immediate);
          await tester.pump();
          expect(app.autoLock.delay, AutoLockDelay.thirtySeconds);
          expect(app.autoLock.changing, isTrue);
          result.complete(AutoLockDelay.immediately);
          await tester.pump();
          expect(app.autoLock.delay, AutoLockDelay.immediately);
          expect(app.autoLock.changing, isFalse);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
