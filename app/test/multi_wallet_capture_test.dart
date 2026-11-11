import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';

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
              throw const NativeFailure('vault_authentication_unavailable');
        }
        await rig.app.refreshInventory();
        switch (scene) {
          case 'settings':
            rig.app.selectSection(AppSection.settings);
          case 'add':
            await rig.app.addWallet();
          case 'full':
            await rig.app.addWallet();
            rig.recovery.onLaunch = () async => RecoveryOutcome.capacityReached;
            await rig.app.beginRestore();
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
            primaryControls: const ['Lock wallet', 'Add another wallet'],
          );
        }
      });
    }
  }
}
