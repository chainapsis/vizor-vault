import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/balanced_text.dart';

void main() {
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
