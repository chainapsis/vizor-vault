import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'Lock drops retained Settings pixels in the first changed frame',
    (tester) async {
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
      expect(find.text('Main'), findsWidgets);
      final lock = Completer<void>();
      rig.vault.onLock = () => lock.future;
      rig.vault.onEntry = () async =>
          throw const NativeFailure('vault_cancelled');
      final pending = rig.app.lockWallet();
      await tester.pump();
      expect(find.text('Main'), findsNothing);
      expect(find.byType(SettingsScreen), findsNothing);
      lock.complete();
      await pending;
      await tester.pumpAndSettle();
    },
  );
  for (final profile in captureViewports) {
    for (final scene in [
      'settings',
      'add',
      'full',
      'removed',
      'auth-unavailable',
    ]) {
      testWidgets('multi-wallet $scene ${profile.name}', (tester) async {
        configureCaptureViewport(tester, profile, safeArea: true);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        if (scene == 'auth-unavailable') {
          rig.vault.onEntry = () async =>
              throw const NativeFailure('vault_unavailable');
        }
        await rig.app.refreshInventory();
        switch (scene) {
          case 'settings':
            rig.app.selectSection(AppSection.settings);
          case 'add':
            await rig.app.addWallet();
          case 'full':
            await rig.app.addWallet();
            rig.vault.capacityReachedValue = true;
            await rig.app.beginRestore();
            expect(rig.app.stage, AppStage.walletFull);
          case 'removed':
            rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
            rig.app.openRetirement();
            await rig.app.launchRetirement();
        }
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(profile.brightness),
            home: RepaintBoundary(
              key: key,
              child: ProductShell(controller: rig.app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: key,
          scenario: 'multi-wallet-$scene',
          viewport: profile,
          primaryControls: const [],
          evidence: {
            'publicFixturesOnly': true,
            'passcodeChangeCopyHeld': true,
          },
        );
        if (scene == 'settings') {
          final list = find.byType(Scrollable).first;
          await tester.drag(list, const Offset(0, -600));
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: key,
            scenario: 'multi-wallet-settings-bottom',
            viewport: profile,
            primaryControls: const ['Lock vault', 'Add more vaults'],
          );
        }
      });
    }
  }
}
