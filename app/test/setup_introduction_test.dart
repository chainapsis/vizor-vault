import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/custody_fakes.dart' show CustodyObservationNative;
import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (const bool.fromEnvironment('VAULT_PUBLIC_SETUP_CAPTURES')) {
    _capturePublicSetup();
  }
  test(
    'Back leaves the public readiness probe without launching recovery',
    () async {
      final pending = Completer<Map<String, dynamic>>();
      final native = CustodyObservationNative()..onProbe = () => pending.future;
      final rig = RetirementRig(native: native)..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.beginRestore();
      rig.app.continueSetupIntroduction();
      final checking = rig.app.inspectProtection();
      expect(rig.app.stage, AppStage.protection);
      expect(rig.app.busy, isTrue);
      await rig.app.goBack();
      expect(rig.app.stage, AppStage.checklist);
      expect(rig.app.setupIntroductionPending, isFalse);
      await rig.app.goBack();
      expect(rig.app.setupIntroductionPending, isTrue);
      await rig.app.goBack();
      expect(rig.app.stage, AppStage.welcome);
      pending.complete(await CustodyObservationNative().probe());
      await checking;
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.recovery.calls, isEmpty);
    },
  );
  for (final another in [false, true]) {
    testWidgets(
      'split introduction keeps content and actions together, another=$another',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 640)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 24, 640),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        if (!another) rig.empty();
        await rig.app.refreshInventory();
        if (another) {
          rig.app.selectSection(AppSection.settings);
          await rig.app.addWallet();
        } else {
          await rig.app.begin();
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final heading = find.text(
          another ? 'Add more vaults' : 'Two phones,\none wallet',
        );
        final last = find.textContaining(
          another ? 'to open that vault.' : 'except QR codes.',
        );
        final next = vaultControl(VaultSemanticIds.setupHowContinue);
        final back = vaultControl(VaultSemanticIds.actionBack);
        for (final target in [heading, last, next, back]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        final dock = tester.getRect(next);
        await tester.ensureVisible(last);
        await tester.pumpAndSettle();
        expect(tester.getRect(last).bottom, lessThanOrEqualTo(dock.top));
        expect(tester.getRect(next), dock);
        expect(back.hitTestable(), findsOneWidget);
        await tester.tap(next);
        await tester.pumpAndSettle();
        expect(find.byType(HowItWorksScreen), findsNothing);
        expect(rig.app.stage, another ? AppStage.welcome : AppStage.checklist);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        if (another) {
          expect(rig.app.section, AppSection.settings);
          expect(rig.app.stage, AppStage.shell);
        } else {
          expect(heading, findsOneWidget);
          await tester.tap(back);
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.welcome);
        }
        expect(rig.recovery.calls, isEmpty);
      },
    );
  }

  for (final restore in [false, true]) {
    test(
      'both setup routes wait for introduction and protection: restore=$restore',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        rig.empty();
        await rig.app.refreshInventory();
        if (restore) {
          await rig.app.beginRestore();
        } else {
          await rig.app.begin();
        }
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupIntroductionPending, isTrue);
        expect(
          rig.app.setupMode,
          restore ? RecoveryMode.restore : RecoveryMode.create,
        );
        expect(rig.recovery.calls, isEmpty);
        rig.app.continueSetupIntroduction();
        expect(rig.app.setupIntroductionPending, isFalse);
        expect(rig.app.stage, AppStage.checklist);
        await rig.app.goBack();
        expect(rig.app.setupIntroductionPending, isTrue);
        await rig.app.goBack();
        expect(rig.app.stage, AppStage.welcome);
        expect(rig.recovery.calls, isEmpty);
      },
    );
  }
  for (final (size, scale, brightness) in [
    (const Size(393, 852), 1.0, Brightness.light),
    (const Size(393, 852), 1.0, Brightness.dark),
    (const Size(375, 812), 1.05, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.dark),
  ]) {
    testWidgets(
      'introduction content and fixed action $size/$scale/$brightness',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        var continued = 0, backed = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: HowItWorksScreen(
              onBack: () => backed++,
              onContinue: () => continued++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Two phones,\none wallet'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Vizor Wallet shows and sends')).dy,
          lessThan(
            tester.getTopLeft(find.text('Vizor Vault holds the keys')).dy,
          ),
        );
        expect(
          find.textContaining('sees your balance and sends transactions'),
          findsOneWidget,
        );
        expect(find.text('Linked by QR codes only'), findsOneWidget);
        expect(find.textContaining("can't spend without it"), findsOneWidget);
        expect(find.text('Continue').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Continue'));
        expect(continued, 1);
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        expect(backed, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

void _capturePublicSetup() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    for (final (scenario, screen) in <(String, Widget)>[
      ('welcome', WelcomeScreen(onCreate: () {}, onRestore: () {})),
      (
        'welcome-added',
        WelcomeScreen(onCreate: () {}, onRestore: () {}, onBack: () {}),
      ),
      ('how-it-works', HowItWorksScreen(onBack: () {}, onContinue: () {})),
    ]) {
      testWidgets('public setup capture $scenario ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: screen,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'port-$scenario',
          viewport: viewport,
          primaryControls: scenario.startsWith('welcome')
              ? const ['Create wallet', 'Restore vault']
              : const ['Continue'],
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
