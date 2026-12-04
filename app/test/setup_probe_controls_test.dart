import 'support/setup_test_steps.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'public probe Back reaches visibly disabled How and Welcome forward controls',
    (t) async {
      final pending = Completer<Map<String, dynamic>>();
      final rig = RetirementRig(
        native: CustodyObservationNative()..onProbe = () => pending.future,
      )..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.beginRestore();
      rig.app.continueSetupIntroduction();
      final checking = rig.app.inspectProtection();
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await t.pump();
      await rig.app.goBack();
      await rig.app.goBack();
      await t.pumpAndSettle();
      expect(find.byType(HowItWorksScreen), findsOneWidget);
      expect(t.widget<VaultButton>(find.byType(VaultButton)).onPressed, isNull);
      await rig.app.goBack();
      await t.pumpAndSettle();
      for (final key in ['welcome-create', 'welcome-restore']) {
        final control = t.widget<Semantics>(
          find
              .descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.byType(Semantics),
              )
              .first,
        );
        expect(control.properties.enabled, isFalse);
        expect(control.properties.onTap, isNull);
      }
      pending.complete(await CustodyObservationNative().probe());
      await checking;
      await t.pumpAndSettle();
      for (final key in ['welcome-create', 'welcome-restore']) {
        expect(
          t
              .widget<Semantics>(
                find
                    .descendant(
                      of: find.byKey(ValueKey(key)),
                      matching: find.byType(Semantics),
                    )
                    .first,
              )
              .properties
              .enabled,
          isTrue,
        );
      }
      expect(rig.recovery.calls, isEmpty);
    },
  );
  for (final inactive in [false, true]) {
    test(
      'native Import cancel stays on the readiness result regardless of a panel visit: $inactive',
      () async {
        final rig = RetirementRig()..empty();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await rig.app.beginRestore();
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        if (inactive) {
          rig.app.onLifecycle(AppLifecycleState.inactive);
          rig.app.onLifecycle(AppLifecycleState.resumed);
        }
        await launchRecoveryThroughLock(rig.app, RecoveryMode.restore);
        expect(rig.app.stage, AppStage.protection);
        expect(rig.app.selectedProfile, isNotNull);
        expect(rig.recovery.calls, hasLength(1));
      },
    );
  }
}
