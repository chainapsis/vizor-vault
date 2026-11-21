import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/ui/app_state.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/how_it_works_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/custody_fakes.dart' show CustodyObservationNative;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
        expect(find.text('How Vizor Vault works'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Phone 1: Vizor Wallet')).dy,
          lessThan(tester.getTopLeft(find.text('Phone 2: Vizor Vault')).dy),
        );
        expect(
          find.text('Can view your balance and transactions'),
          findsOneWidget,
        );
        expect(find.text('Doesn’t sync transaction history'), findsOneWidget);
        expect(find.text('Can’t sign or spend'), findsOneWidget);
        expect(find.text('Continue').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Continue'));
        expect(continued, 1);
        await tester.tap(find.byTooltip('Back'));
        expect(backed, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
