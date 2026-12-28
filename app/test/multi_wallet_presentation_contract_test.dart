import 'dart:async';
import 'dart:ui' as ui;

import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_outcome_screens.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/account_display_native_fake.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  testWidgets('entry timeout only asks for another unlock', (tester) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    rig.vault.onEntry = () async => throw const NativeFailure('vault_expired');
    await rig.app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unlock timed out'), findsOneWidget);
    expect(find.textContaining('PIN or password again'), findsOneWidget);
    expect(find.text('Storage could not be checked'), findsNothing);
    expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
  });

  testWidgets(
    'cancelled numeric entry never resurrects the old OS unlock screen',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unlock wallet'), findsNothing);
      expect(find.text('Wallet locked'), findsNothing);
      expect(find.text('Enter this vault’s PIN or password'), findsOneWidget);
      expect(find.text('Storage could not be checked'), findsNothing);
      expect(
        find.text('Unlock was cancelled. Try again to open a vault.'),
        findsOneWidget,
      );
      expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
      expect(rig.app.hasLockedVault, isFalse);
    },
  );
  testWidgets(
    'untouched addition explanation Back returns to Settings without Lock',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final back = vaultControl(VaultSemanticIds.actionBack);
      expect(back.hitTestable(), findsOneWidget);
      expect(tester.widget<Semantics>(back).properties.label, 'Back');
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );
  for (final remaining in [VaultState.empty, VaultState.locked]) {
    testWidgets(
      'folded removal result stays terminal without reading $remaining storage',
      (tester) async {
        const hinge = Rect.fromLTWH(420, 0, 24, 320);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 320)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        // Let the open wallet publish its initial summary before measuring removal.
        await rig.app.refreshInventory();
        await tester.pump();
        expect(rig.app.savedWalletCount, 1);
        final lookups = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformCapabilityClient.channel,
          (call) async {
            if (call.method == 'selectedWalletSummary' ||
                call.method == 'selectedWalletDisplayIdentity') {
              lookups.add(call.method);
            }
            return accountDisplayNativeReply(call);
          },
        );
        final vault = rig.vault;
        final reads = (
          vault.inspections,
          vault.authenticatedInspections,
          vault.capacityReads,
        );
        rig.retirement.onLaunch = (_) async {
          vault.state = remaining;
          return RetirementStatus.removed;
        };
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.app.stage, AppStage.walletRemoved);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final screen = find.byType(WalletRemovedScreen);
        expect(
          vaultSemanticsControl('vault.screen.wallet_removed'),
          findsOneWidget,
        );
        expect(
          tester.widget<VaultTaskFrame>(find.byType(VaultTaskFrame)).minimum,
          const Size(272, 96),
        );
        final title = find.text('Vault removed');
        final detail = find.text('Close Vizor Vault and open it again.');
        for (final target in [find.byType(ResultBadge), title, detail]) {
          expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
        }
        expect(
          find.ancestor(of: title, matching: find.byType(VaultTaskFrame)),
          findsOneWidget,
        );
        expect(
          tester
              .widgetList<Text>(
                find.descendant(of: screen, matching: find.bySubtype<Text>()),
              )
              .map((text) => text.data),
          ['Vault removed', 'Close Vizor Vault and open it again.'],
        );
        final result = tester.widget<ResultScaffold>(
          find.byType(ResultScaffold),
        );
        expect(result.actions, isEmpty);
        expect(result.handlesSystemBack, isFalse);
        expect(vaultControl(VaultSemanticIds.actionBack), findsNothing);
        await tester.ensureVisible(detail);
        await tester.pumpAndSettle();
        expect(
          Scrollable.of(tester.element(detail)).position.pixels,
          greaterThan(0),
        );
        expect(tester.getRect(detail).bottom, lessThanOrEqualTo(hinge.height));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.walletRemoved);
        expect(screen, findsOneWidget);
        expect(rig.app.savedWalletCount, isNull);
        expect(rig.app.selectedWalletNumber, isNull);
        expect((
          vault.inspections,
          vault.authenticatedInspections,
          vault.capacityReads,
        ), reads);
        expect(lookups, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('wallet status screens have only approved copy and actions', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const WalletRemovedScreen(),
      ),
    );
    expect(find.text('Vault removed'), findsOneWidget);
    expect(find.text('Close Vizor Vault and open it again.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    final removed = tester.widget<ResultScaffold>(find.byType(ResultScaffold));
    expect(removed.actions, isEmpty);
    expect(
      tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
      ResultTone.ok,
    );
    expect(
      find.ancestor(
        of: find.byType(ResultBadge),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Padding &&
              widget.padding == const EdgeInsets.symmetric(horizontal: 24),
        ),
      ),
      findsOneWidget,
    );
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: WalletFullScreen(onDone: () => closed++),
      ),
    );
    expect(find.text('Can’t add a vault'), findsOneWidget);
    final capacity = tester.widget<ResultScaffold>(find.byType(ResultScaffold));
    expect(capacity.actions, hasLength(1));
    expect(
      tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
      ResultTone.neutral,
    );
    final frame = tester.getRect(find.byType(ResultScaffold));
    expect(frame.width, 680);
    expect(frame.center.dx, tester.getCenter(find.byType(WalletFullScreen)).dx);
    final dock = tester.getRect(find.byWidget(capacity.actions.single));
    expect(dock.left - frame.left, 24);
    expect(frame.right - dock.right, 24);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    final phone = tester.widget<ResultScaffold>(find.byType(ResultScaffold));
    expect(tester.getTopLeft(find.byWidget(phone.actions.single)).dx, 24);
    expect(
      find.text('This phone holds up to 5 vaults. Remove one first.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Done'));
    expect(closed, 1);
  });

  for (final systemBack in [false, true]) {
    testWidgets(
      'folded wallet limit scrolls at large text and returns to Settings via ${systemBack ? 'Back' : 'Done'}',
      (tester) async {
        const hinge = Rect.fromLTWH(420, 0, 24, 420);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 420)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        await rig.app.addWallet();
        rig.vault.capacityReachedValue = true;
        await rig.app.begin();
        expect(rig.app.stage, AppStage.walletFull);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final title = find.text('Can’t add a vault');
        expect(
          vaultSemanticsControl('vault.screen.wallet_full'),
          findsOneWidget,
        );
        expect(
          tester.widget<VaultTaskFrame>(find.byType(VaultTaskFrame)).minimum,
          const Size(272, 170),
        );
        final detail = find.text(
          'This phone holds up to 5 vaults. Remove one first.',
        );
        final action = tester
            .widget<ResultScaffold>(find.byType(ResultScaffold))
            .actions
            .single;
        final done = find.byWidget(action);
        for (final target in [find.byType(ResultBadge), title, detail, done]) {
          expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
        }
        expect(
          find.ancestor(of: title, matching: find.byType(VaultTaskFrame)),
          findsOneWidget,
        );
        final dock = tester.getRect(done);
        await tester.ensureVisible(detail);
        await tester.pumpAndSettle();
        expect(
          Scrollable.of(tester.element(detail)).position.pixels,
          greaterThan(0),
        );
        expect(tester.getRect(detail).bottom, lessThanOrEqualTo(dock.top));
        expect(tester.getRect(done), dock);
        expect(find.text('Done').hitTestable(), findsOneWidget);
        if (systemBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.text('Done'));
        }
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.section, AppSection.settings);
        expect(rig.vault.walletLocks, 0);
        expect(rig.vault.authenticatedInspections, 1);
        expect(rig.recovery.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('manual Settings keeps lock and native security actions', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    rig.vault.unlockSettings = const VaultUnlockSettings(
      usesPassword: true,
      biometricName: 'Face ID',
      biometricEnabled: false,
      biometricAvailable: true,
    );
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    expect(rig.app.connections, isNull);
    final lock = vaultControl(VaultSemanticIds.settingsLockWallet);
    final change = vaultControl(VaultSemanticIds.settingsChangePasscode);
    final biometrics = vaultControl(VaultSemanticIds.settingsBiometrics);
    final unlockMethod = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    expect(tester.widget<Semantics>(unlockMethod).properties.enabled, isTrue);
    expect(
      find.descendant(of: unlockMethod, matching: find.text('Password')),
      findsOneWidget,
    );
    expect(change, findsNothing);
    expect(biometrics, findsNothing);
    expect(find.text('Protected by'), findsNothing);
    expect(tester.widget<Semantics>(lock).properties.enabled, isTrue);
    expect(
      find.descendant(of: lock, matching: find.text('Lock Vizor Vault')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: lock, matching: find.byIcon(VaultIcons.chevronRight)),
      findsNothing,
    );
    await Scrollable.ensureVisible(tester.element(lock), alignment: .5);
    await tester.pumpAndSettle();
    expect(lock.hitTestable(), findsOneWidget);

    String? changeId;
    rig.vault.onChangePasscode = (id) async {
      changeId = id;
      return PasscodeChangeOutcome.changed;
    };
    var biometricConfigurations = 0;
    final nativeFinish = Completer<void>();
    rig.vault.onConfigureBiometrics = () async {
      biometricConfigurations++;
      await nativeFinish.future;
      rig.vault.unlockSettings = const VaultUnlockSettings(
        usesPassword: true,
        biometricName: 'Face ID',
        biometricEnabled: true,
        biometricAvailable: true,
      );
    };
    await Scrollable.ensureVisible(tester.element(unlockMethod), alignment: .5);
    await tester.tap(unlockMethod);
    await tester.pumpAndSettle();
    expect(tester.widget<Semantics>(change).properties.enabled, isTrue);
    expect(tester.widget<Semantics>(biometrics).properties.enabled, isTrue);
    expect(find.text('Change password'), findsOneWidget);
    await Scrollable.ensureVisible(tester.element(change), alignment: .5);
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(changeId, isNotNull);
    expect(find.text('Vault unlock credential changed.'), findsOneWidget);
    await Scrollable.ensureVisible(tester.element(biometrics), alignment: .5);
    await tester.tap(biometrics);
    await tester.pump();
    expect(biometricConfigurations, 1);
    expect(tester.widget<Semantics>(biometrics).properties.toggled, isFalse);
    nativeFinish.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<Semantics>(biometrics).properties.toggled, isTrue);
  });

  testWidgets('failed unlock metadata keeps biometrics visible and retryable', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    var failRead = true;
    rig.vault
      ..unlockSettings = const VaultUnlockSettings(
        usesPassword: false,
        biometricName: 'Fingerprint',
        biometricEnabled: true,
        biometricAvailable: true,
      )
      ..onReadUnlockSettings = () async {
        if (failRead) throw StateError('Synthetic public metadata failure');
        return rig.vault.unlockSettings;
      };
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final unlockMethod = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    await Scrollable.ensureVisible(tester.element(unlockMethod), alignment: .5);
    await tester.pumpAndSettle();
    expect(unlockMethod.hitTestable(), findsOneWidget);
    await tester.tap(unlockMethod);
    await tester.pumpAndSettle();

    final biometrics = vaultControl(VaultSemanticIds.settingsBiometrics);
    expect(biometrics, findsOneWidget);
    expect(
      find.descendant(
        of: biometrics,
        matching: find.text('Couldn’t load. Tap to retry.'),
      ),
      findsOneWidget,
    );
    expect(tester.widget<Semantics>(biometrics).properties.enabled, isTrue);
    expect(tester.widget<Semantics>(biometrics).properties.toggled, isNull);
    expect(rig.vault.unlockSettingsReads, greaterThanOrEqualTo(2));

    failRead = false;
    await tester.tap(biometrics);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: biometrics, matching: find.text('Fingerprint')),
      findsOneWidget,
    );
    expect(tester.widget<Semantics>(biometrics).properties.enabled, isTrue);
    expect(tester.widget<Semantics>(biometrics).properties.toggled, isTrue);
  });

  testWidgets('biometric change repeats an overlapping metadata read', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    const disabled = VaultUnlockSettings(
      usesPassword: false,
      biometricName: 'Fingerprint',
      biometricEnabled: false,
      biometricAvailable: true,
    );
    const enabled = VaultUnlockSettings(
      usesPassword: false,
      biometricName: 'Fingerprint',
      biometricEnabled: true,
      biometricAvailable: true,
    );
    rig.vault.unlockSettings = disabled;
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();

    final initialRead = Completer<VaultUnlockSettings>();
    rig.vault.onReadUnlockSettings = () async {
      if (!initialRead.isCompleted) return initialRead.future;
      return rig.vault.unlockSettings;
    };
    var configurations = 0;
    rig.vault.onConfigureBiometrics = () async {
      configurations++;
      rig.vault.unlockSettings = enabled;
    };
    final unlockMethod = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    await Scrollable.ensureVisible(tester.element(unlockMethod), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(unlockMethod);
    await tester.pump();

    final biometrics = vaultControl(VaultSemanticIds.settingsBiometrics);
    expect(tester.widget<Semantics>(biometrics).properties.toggled, isFalse);
    await tester.tap(biometrics);
    await tester.pump();
    expect(rig.vault.unlockSettings, enabled);
    expect(rig.app.busy, isFalse);
    expect(tester.widget<Semantics>(biometrics).properties.enabled, isFalse);
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.actionBack))
          .properties
          .enabled,
      isFalse,
    );
    await tester.tap(biometrics, warnIfMissed: false);
    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await tester.pump();
    expect(configurations, 1);
    expect(find.text('Unlock method'), findsOneWidget);
    final readsAfterConfigure = rig.vault.unlockSettingsReads;

    initialRead.complete(disabled);
    await tester.pumpAndSettle();

    expect(rig.vault.unlockSettingsReads, readsAfterConfigure + 1);
    expect(tester.widget<Semantics>(biometrics).properties.toggled, isTrue);
  });
  testWidgets('returning from Unlock method reloads the Settings credential', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    await Scrollable.ensureVisible(tester.element(unlock), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    final reads = rig.vault.unlockSettingsReads;
    rig.vault.unlockSettings = const VaultUnlockSettings(
      usesPassword: true,
      biometricName: 'Face ID',
      biometricEnabled: true,
      biometricAvailable: true,
    );
    await tester.tap(find.byType(BackChevron));
    await tester.pumpAndSettle();
    expect(rig.vault.unlockSettingsReads, reads + 1);
    expect(
      find.descendant(
        of: unlock,
        matching: find.text('Password, then Face ID'),
      ),
      findsNothing,
    );
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    expect(find.text('Change password'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.settingsBiometrics))
          .properties
          .toggled,
      isTrue,
    );
  });
}
