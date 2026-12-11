import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';

import 'hidden_vault_notice_test.dart' show mountSettings, tapHiddenVault;
import 'support/app_appearance_fake.dart';
import 'security_log_test.dart' show RecordingSecurityLog;
import 'support/vault_semantic_finders.dart';

Future<void> openTheme(WidgetTester tester) async {
  final row = vaultControl(VaultSemanticIds.settingsTheme);
  await Scrollable.ensureVisible(tester.element(row), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'keyboard arrows apply without closing; Enter closes and Escape retains the choice',
    (tester) async {
      final native = MemoryAppAppearance();
      await mountSettings(
        tester,
        readyProfile: true,
        appearanceService: native,
      );
      await openTheme(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(native.value, AppAppearance.light);
      expect(find.text('Applies to this app on this device.'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Applies to this app on this device.'), findsNothing);
      final row = tester.widget<Pressable>(
        find.ancestor(
          of: vaultControl(VaultSemanticIds.settingsTheme),
          matching: find.byType(Pressable),
        ),
      );
      expect(row.focusNode!.hasFocus, isTrue);
      await openTheme(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(native.value, AppAppearance.dark);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Applies to this app on this device.'), findsNothing);
      expect(native.value, AppAppearance.dark);
    },
  );

  testWidgets('changing app appearance records no Security log signal', (
    tester,
  ) async {
    final log = RecordingSecurityLog();
    await mountSettings(tester, readyProfile: true, securityLogService: log);
    final before = [...log.signals];
    await openTheme(tester);
    await tester.tap(vaultControl('vault.settings.theme.dark'));
    await tester.pumpAndSettle();
    expect(log.signals, before);
  });

  testWidgets('the theme chooser fits the existing iPad layout at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(2048, 2732);
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mountSettings(tester, readyProfile: true);
    await openTheme(tester);
    expect(
      vaultControl('vault.settings.theme.dark').hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Display offers all modes and a confirmed choice closes the sheet',
    (tester) async {
      final native = MemoryAppAppearance();
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        appearanceService: native,
      );
      expect(find.text('Display'), findsOneWidget);
      await openTheme(tester);
      expect(find.text('Applies to this app on this device.'), findsOneWidget);
      for (final mode in AppAppearance.values) {
        expect(
          vaultControl('vault.settings.theme.${mode.name}'),
          findsOneWidget,
        );
      }
      await tester.tap(vaultControl('vault.settings.theme.dark'));
      await tester.pumpAndSettle();
      expect(rig.app.appearance.selection, AppAppearance.dark);
      expect(native.value, AppAppearance.dark);
      expect(find.text('Applies to this app on this device.'), findsNothing);
    },
  );

  testWidgets('dismissing the sheet leaves the persisted choice unchanged', (
    tester,
  ) async {
    final native = MemoryAppAppearance()..value = AppAppearance.dark;
    await mountSettings(tester, readyProfile: true, appearanceService: native);
    await openTheme(tester);
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(native.value, AppAppearance.dark);
    expect(native.writes, 0);
  });

  testWidgets(
    'an extra-word change remains app-wide after returning to the base vault',
    (tester) async {
      final native = MemoryAppAppearance();
      final rig = await mountSettings(
        tester,
        readyProfile: true,
        appearanceService: native,
      );
      await tapHiddenVault(tester);
      await openTheme(tester);
      await tester.tap(vaultControl('vault.settings.theme.dark'));
      await tester.pumpAndSettle();
      await rig.app.closePassphraseWallet();
      await tester.pumpAndSettle();
      expect(rig.app.appearance.selection, AppAppearance.dark);
      expect(native.value, AppAppearance.dark);
      expect(native.writes, 1);
    },
  );
}
