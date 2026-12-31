import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/settings/native/auto_lock_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';

import 'hidden_vault_notice_test.dart' show mountSettings;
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
  testWidgets(
    'Auto-lock read and save failures keep the sheet open for retry',
    (tester) async {
      var failRead = true;
      var writes = 0;
      await mountSettings(
        tester,
        readyProfile: true,
        native: (call) async {
          if (call.method == 'autoLockRead' && !failRead) {
            return {'version': 1, 'delaySeconds': 30};
          }
          if (call.method == 'autoLockSet') writes++;
          throw MissingPluginException(call.method);
        },
      );
      final row = vaultControl(VaultSemanticIds.settingsAutoLock);
      await Scrollable.ensureVisible(tester.element(row), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(
        find.text('Couldn’t read Auto-lock. Check the setting again.'),
        findsOneWidget,
      );
      final retry = find.text('Check setting again');
      failRead = false;
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(retry, findsNothing);
      final selected = vaultControl('vault.settings.auto_lock.thirtySeconds');
      expect(
        find.descendant(of: selected, matching: find.text('Selected')),
        findsOneWidget,
      );
      final minute = vaultControl('vault.settings.auto_lock.oneMinute');
      await tester.ensureVisible(minute);
      await tester.tap(minute);
      await tester.pumpAndSettle();
      expect(
        find.text('Couldn’t confirm the change. Check the setting again.'),
        findsOneWidget,
      );
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(retry, findsNothing);
      expect(writes, 1);
      expect(find.byType(VaultSheetContents), findsOneWidget);
    },
  );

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
          final offset = Scrollable.of(tester.element(row)).position.pixels;
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: large);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          await tester.tap(row);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final sheet = find.byType(VaultSheetContents);
          expect(sheet, findsOneWidget);
          expect(tester.widget<VaultSheetContents>(sheet).title, 'Auto-lock');
          expect(find.byType(VaultFloatingSheet), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 500));
          final immediate = vaultControl(
            'vault.settings.auto_lock.immediately',
          );
          await tester.ensureVisible(immediate);
          await tester.pump();
          expect(
            find.descendant(
              of: vaultControl('vault.settings.auto_lock.thirtySeconds'),
              matching: find.text('Selected'),
            ),
            findsOneWidget,
          );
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
          final writes = <AutoLockDelay>[];
          preference.onSet = (delay) {
            writes.add(delay);
            return result.future;
          };
          await tester.tap(immediate);
          await tester.pump();
          expect(app.autoLock.delay, AutoLockDelay.thirtySeconds);
          expect(app.autoLock.changing, isTrue);
          expect(tester.widget<VaultSheetContents>(sheet).onClose, isNull);
          await tester.binding.handlePopRoute();
          await tester.pump();
          expect(immediate, findsOneWidget);

          // Fold while the native write is outstanding.
          const hinge = Rect.fromLTWH(420, 0, 24, 800);
          tester.view
            ..physicalSize = const Size(864, 800)
            ..displayFeatures = const [
              ui.DisplayFeature(
                bounds: hinge,
                type: ui.DisplayFeatureType.hinge,
                state: ui.DisplayFeatureState.postureHalfOpened,
              ),
            ];
          addTearDown(tester.view.resetDisplayFeatures);
          await tester.pumpAndSettle();
          final minute = vaultControl('vault.settings.auto_lock.oneMinute');
          final note = find.textContaining('Locking this phone');
          for (final target in [
            find.descendant(of: sheet, matching: find.text('Auto-lock')),
            immediate,
            vaultControl('vault.settings.auto_lock.thirtySeconds'),
            minute,
            note,
          ]) {
            expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
          }
          await tester.ensureVisible(minute);
          await tester.pumpAndSettle();
          expect(
            tester
                .getSemantics(minute)
                .getSemanticsData()
                .hasAction(ui.SemanticsAction.tap),
            isFalse,
          );
          await tester.tapAt(tester.getCenter(minute));
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(minute, findsOneWidget);
          expect(writes, [AutoLockDelay.immediately]);
          expect(app.autoLock.delay, AutoLockDelay.thirtySeconds);

          await tester.ensureVisible(note);
          await tester.pumpAndSettle();
          expect(tester.getRect(note).bottom, lessThanOrEqualTo(800));
          result.complete(AutoLockDelay.immediately);
          await tester.pump();
          expect(app.autoLock.delay, AutoLockDelay.immediately);
          expect(app.autoLock.changing, isFalse);
          await tester.pumpAndSettle();
          expect(sheet, findsNothing);
          expect(app.section, AppSection.settings);
          // Wider rows can shorten the list and clamp the saved offset.
          final list = Scrollable.of(tester.element(row)).position;
          expect(list.pixels, offset.clamp(0, list.maxScrollExtent));
          await Scrollable.ensureVisible(tester.element(row), alignment: .5);
          await tester.pumpAndSettle();
          expect(row.hitTestable(), findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.text('Immediately')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
