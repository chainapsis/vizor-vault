import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/dashed_outline.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('manual check is a dashed ring, not ok or warn $brightness', (
      t,
    ) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: const Scaffold(
            body: StatusRow(
              label: 'Airplane Mode',
              state: CheckState.manual,
              value: 'Check manually',
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final glyph = find.byType(StatusGlyph);
      expect(glyph, findsOneWidget);
      expect(t.getSize(glyph), const Size.square(26));
      expect(
        find.descendant(
          of: glyph,
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is DashedOutlinePainter,
          ),
        ),
        findsOneWidget,
      );
      expect(find.descendant(of: glyph, matching: find.text('?')), findsOne);
      expect(find.text('Check manually'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
