import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_action.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets(
    'quiet action preserves pointer keyboard and semantic activation',
    (tester) async {
      var calls = 0;
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: VaultTextAction(
                label: 'Back to Home',
                identifier: 'quiet-action',
                onPressed: () => calls++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final label = tester.widget<Text>(find.text('Back to Home'));
        expect(label.style?.fontSize, 16);
        expect(label.style?.height, 22 / 16);
        expect(label.style?.fontWeight, FontWeight.w600);
        expect(tester.getSize(find.byType(VaultTextAction)).height, 54);
        expect(
          tester.getCenter(find.text('Back to Home')).dy,
          tester.getCenter(find.byType(VaultTextAction)).dy,
        );
        await tester.tap(find.text('Back to Home'));
        expect(calls, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(calls, 2);
        tester.semantics.tap(vaultSemanticsControl('quiet-action'));
        await tester.pump();
        expect(calls, 3);
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final busy in [false, true]) {
    testWidgets('unavailable quiet action blocks activation busy=$busy', (
      tester,
    ) async {
      var calls = 0;
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: VaultTextAction(
                label: 'Check an address',
                identifier: 'quiet-action',
                onPressed: busy ? () => calls++ : null,
                busy: busy,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Check an address'));
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(calls, 0);
        expect(
          tester
              .getSemantics(vaultControl('quiet-action'))
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isFalse,
        );
        if (busy) {
          final label = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text('Check an address'),
              matching: find.byType(RichText),
            ),
          );
          expect(
            label.text.style?.color,
            tester.element(find.text('Check an address')).colors.ink,
          );
        }
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('quiet action grows with wrapped text and retains its icon', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Center(
              child: SizedBox(
                width: 180,
                child: VaultTextAction(
                  label: 'Ignore until Vizor Vault closes',
                  icon: const Icon(Icons.info_outline),
                  onPressed: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final size = tester.getSize(find.byType(VaultTextAction));
    expect(size.width, 180);
    expect(size.height, greaterThan(54));
    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
