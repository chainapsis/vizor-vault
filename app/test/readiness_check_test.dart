import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/readiness_check_screen.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'retirement_controller_test.dart' show RetirementRig;

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets('320 at 200 percent keeps every checking word whole', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ReadinessCheckScreen(onBack: () {}),
      ),
    );
    await tester.pump();
    const label = 'Checking your device';
    final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
    for (final word in RegExp(r'\S+').allMatches(label)) {
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(baseOffset: word.start, extentOffset: word.end),
        ),
        hasLength(1),
        reason: 'The checking circle must not split ${word.group(0)}.',
      );
    }
    expect(tester.takeException(), isNull);
  });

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
