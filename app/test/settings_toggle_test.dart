import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/settings_toggle.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final direction in TextDirection.values) {
      testWidgets('${platform.name} committed toggle inputs $direction', (
        tester,
      ) async {
        final requests = <bool>[];
        var available = true, fenced = false, value = false;
        Widget page() => MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          home: Scaffold(
            body: Directionality(
              textDirection: direction,
              child: Center(
                child: VaultSettingsToggle(
                  value: value,
                  available: available,
                  onChanged: fenced ? null : requests.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpWidget(page());
        final toggle = find.byType(VaultSettingsToggle);
        final painted = find.byType(Switch);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(requests, [true]);
        expect(tester.widget<Switch>(painted).value, isFalse);
        final drag = await tester.startGesture(tester.getCenter(toggle));
        await drag.moveBy(Offset(direction == TextDirection.ltr ? 40 : -40, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await drag.moveBy(Offset(direction == TextDirection.ltr ? 20 : -20, 0));
        expect(requests, [true]);
        expect(tester.widget<Switch>(painted).value, isFalse);
        await drag.up();
        await tester.pumpAndSettle();
        expect(requests, [true, true]);
        expect(tester.widget<Switch>(painted).value, isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(requests, [true, true, true]);

        fenced = true;
        await tester.pumpWidget(page());
        await tester.pumpAndSettle();
        final semantics = tester.getSemantics(toggle).getSemanticsData();
        expect(semantics.flagsCollection.isEnabled, Tristate.isFalse);
        expect(semantics.hasAction(SemanticsAction.tap), isFalse);
        expect(tester.widget<Switch>(painted).onChanged, isNotNull);
        await tester.tap(toggle, warnIfMissed: false);
        await tester.drag(toggle, const Offset(80, 0), warnIfMissed: false);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(requests, [true, true, true]);

        value = true;
        await tester.pumpWidget(page());
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(painted).value, isTrue);
        available = false;
        await tester.pumpWidget(page());
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(painted).onChanged, isNull);
        expect(requests, [true, true, true]);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
