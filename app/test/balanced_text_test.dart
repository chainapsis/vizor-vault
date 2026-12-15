import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:vizor_vault/core/design/widgets/balanced_text.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets(
    'balancing preserves a product-name group that fits the viewport',
    (tester) async {
      const title = 'Check for a Vizor Vault update';
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.5)),
              child: Scaffold(
                body: SizedBox(
                  width: 272,
                  child: BalancedText(
                    title,
                    style: context.type.title,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(title), matching: find.byType(RichText)),
      );
      final text = paragraph.text.toPlainText();
      const group = 'Vizor\u00a0Vault';
      final start = text.indexOf(group);
      expect(start, greaterThanOrEqualTo(0));
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + group.length),
      );
      expect(boxes, hasLength(1));
      expect(boxes.single.left, greaterThanOrEqualTo(0));
      expect(boxes.single.right, lessThanOrEqualTo(paragraph.size.width));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('an enlarged product name breaks between complete words', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: Scaffold(
              body: SizedBox(
                width: 272,
                child: BalancedText(
                  'Check for a Vizor Vault update',
                  style: context.type.title,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byType(RichText).first,
    );
    final text = paragraph.text.toPlainText();
    expect(paragraph.textScaler.scale(30), 60);
    for (final word in ['Vizor', 'Vault']) {
      final start = text.indexOf(word);
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: start + word.length),
        ),
        hasLength(1),
        reason: word,
      );
    }
    expect(tester.takeException(), isNull);
  });
  for (final status in [false, true]) {
    testWidgets(
      'large ${status ? 'status facts' : 'balanced title'} keep whole words',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: 272,
                      child: status
                          ? const StatusRow(
                              label: 'Network connection',
                              state: CheckState.idle,
                              value: 'Check manually',
                            )
                          : BalancedText(
                              'No connection detected',
                              textAlign: TextAlign.center,
                              style: context.type.title2,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final word
            in status
                ? ['Network', 'connection', 'Check', 'manually']
                : ['connection', 'detected']) {
          final finder = find.byWidgetPredicate(
            (widget) =>
                widget is RichText && widget.text.toPlainText().contains(word),
          );
          final paragraph = tester.renderObject<RenderParagraph>(finder);
          final text = paragraph.text.toPlainText();
          final start = text.indexOf(word);
          expect(
            paragraph.getBoxesForSelection(
              TextSelection(
                baseOffset: start,
                extentOffset: start + word.length,
              ),
            ),
            hasLength(1),
            reason: word,
          );
        }
        if (status) {
          expect(
            tester.getTopLeft(find.text('Check manually')).dy,
            greaterThan(
              tester.getBottomLeft(find.text('Network connection')).dy,
            ),
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('updates rendered line breaks when softWrap changes', (
    tester,
  ) async {
    const original = 'First line. Second line.';
    const balanced = 'First line.\nSecond line.';

    Future<void> pumpText({required bool softWrap}) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 140,
            child: BalancedText(
              original,
              style: const TextStyle(fontFamily: 'Ahem', fontSize: 10),
              softWrap: softWrap,
            ),
          ),
        ),
      ),
    );

    String renderedText() =>
        tester.widget<RichText>(find.byType(RichText)).text.toPlainText();

    await pumpText(softWrap: true);
    expect(renderedText(), balanced);

    await pumpText(softWrap: false);
    expect(renderedText(), original);

    await pumpText(softWrap: true);
    expect(renderedText(), balanced);
  });
}
