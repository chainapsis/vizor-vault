import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/readiness_check_screen.dart';

import 'support/custody_fakes.dart';
import 'retirement_controller_test.dart' show RetirementRig;

void main() {
  testWidgets('readiness displays only the existing pending native probe', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    final native = CustodyObservationNative()..onProbe = () => pending.future;
    final rig = RetirementRig(native: native)..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    final probing = rig.app.inspectProtection();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ListenableBuilder(
          listenable: rig.app,
          builder: (context, _) => ProtectionScreen(controller: rig.app),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ReadinessCheckScreen), findsOneWidget);
    expect(
      find.text('Checking how this phone can protect your keys'),
      findsOneWidget,
    );
    expect(find.byType(FilledButton), findsNothing);
    expect(native.probeCalls, 1);
    pending.complete(await CustodyObservationNative().probe());
    await probing;
    await tester.pumpAndSettle();
    expect(find.byType(ReadinessCheckScreen), findsNothing);
    expect(native.probeCalls, 1);
  });
}
