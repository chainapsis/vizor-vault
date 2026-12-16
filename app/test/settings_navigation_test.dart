import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/navigation/settings_navigation.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;

void main() {
  test('an explicit preparation result takes precedence over expiry', () async {
    expect(await settingsPreparationAllowsEntry(Future.value(false)), isFalse);
    expect(await settingsPreparationAllowsEntry(Future.value(true)), isTrue);
  });

  testWidgets('a cancelled opening cannot release a newer Settings request', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    final app = rig.app;
    await app.refreshInventory();
    await tester.pumpAndSettle();
    final first = Completer<VaultUnlockSettings>();
    final second = Completer<VaultUnlockSettings>();
    rig.vault.onReadUnlockSettings = () => first.future;
    final cancelled = app.openSettings();
    app.selectSection(AppSection.home);
    rig.vault.onReadUnlockSettings = () => second.future;
    final current = app.openSettings();
    expect(rig.vault.unlockSettingsReads, 2);

    first.complete(rig.vault.unlockSettings);
    await tester.pump();
    await cancelled;
    expect(app.section, AppSection.home);
    await app.openSettings();
    expect(app.section, AppSection.home);
    expect(rig.vault.unlockSettingsReads, 2);

    const latest = VaultUnlockSettings(
      usesPassword: true,
      biometricName: 'Face ID',
      biometricEnabled: true,
      biometricAvailable: true,
    );
    second.complete(latest);
    await tester.pump();
    await current;
    expect(app.section, AppSection.settings);
    expect(app.settingsPresentation?.unlock, same(latest));
  });

  testWidgets(
    'a security change invalidates pending Offline update navigation',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final app = rig.app;
      await app.refreshInventory();
      await tester.pumpAndSettle();
      app.selectSection(AppSection.settings);
      final stale = Completer<VaultUnlockSettings>();
      rig.vault.onReadUnlockSettings = () => stale.future;
      final opening = app.openOfflineUpdate();
      final revision = app.walletSecuritySettingsRevision;
      await app.configureVaultBiometrics();
      expect(app.walletSecuritySettingsRevision, revision + 1);

      stale.complete(rig.vault.unlockSettings);
      await tester.pump();
      await opening;
      expect(app.stage, AppStage.shell);
      expect(app.section, AppSection.settings);
      expect(app.settingsPresentation, isNull);

      rig.vault.onReadUnlockSettings = null;
      await app.openOfflineUpdate();
      expect(app.stage, AppStage.offlineUpdate);
      app.closeOfflineUpdate();
      expect(app.stage, AppStage.shell);
      expect(app.settingsPresentation?.unlock, same(rig.vault.unlockSettings));
      expect(rig.vault.unlockSettingsReads, 2);
    },
  );

  for (final offline in [false, true]) {
    final destination = offline ? 'Offline update' : 'Settings';
    for (final cancel in [false, true]) {
      testWidgets('$destination waits up to 300 ms, cancel=$cancel', (
        tester,
      ) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        final app = rig.app;
        await app.refreshInventory();
        await tester.pumpAndSettle();
        if (offline) app.selectSection(AppSection.settings);
        final source = app.section;
        final unlock = Completer<VaultUnlockSettings>();
        rig.vault.onReadUnlockSettings = () => unlock.future;

        final opening = offline ? app.openOfflineUpdate() : app.openSettings();
        if (!offline) await app.openSettings();
        expect(rig.vault.unlockSettingsReads, 1);
        await tester.pump(const Duration(milliseconds: 299));
        expect(app.stage, AppStage.shell);
        expect(app.section, source);

        final target = (
          offline && !cancel ? AppStage.offlineUpdate : AppStage.shell,
          cancel ? AppSection.home : AppSection.settings,
        );
        if (cancel) app.selectSection(AppSection.home);
        await tester.pump(const Duration(milliseconds: 1));
        expect((app.stage, app.section), target);
        await opening;

        unlock.complete(rig.vault.unlockSettings);
        await tester.pump();
        expect((app.stage, app.section), target);
        // Cancelling on Home invalidates the navigation token only.
        if (cancel && !offline) {
          expect(
            app.settingsPresentation?.unlock,
            same(rig.vault.unlockSettings),
          );
        } else {
          expect(app.settingsPresentation, isNull);
        }
      });
    }
  }
}
