import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart' show formatZat;
import 'package:vault/ui/haze_components.dart';

void main() {
  const vectors = <int, String>{
    0: '0',
    1: '0.00000001',
    10: '0.0000001',
    100000000: '1',
    100000010: '1.0000001',
    123456789: '1.23456789',
    2100000000000000: '21000000',
  };

  test('amount splitting keeps exact semantics and eight visual digits', () {
    for (final MapEntry(key: amount, value: expected) in vectors.entries) {
      expect(formatZat(amount), '$expected ZEC', reason: '$amount zat');
      final split = splitZat(amount);
      expect(split.significant, expected, reason: '$amount zat');
      expect(
        '${split.significant}${split.trailing}',
        '${amount ~/ 100000000}.${(amount % 100000000).toString().padLeft(8, '0')}',
        reason: '$amount zat',
      );
    }
    expect(() => formatZat(-1), throwsFormatException);
    expect(() => splitZat(-1), throwsFormatException);
  });

  testWidgets('amount spans render insignificant digits in a quieter colour', (
    tester,
  ) async {
    late List<InlineSpan> spans;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            spans = hazeAmountSpans(context, 123450000);
            return Text.rich(TextSpan(children: spans));
          },
        ),
      ),
    );

    expect(spans, hasLength(3));
    expect(
      spans.map((span) => span.toPlainText()).join(),
      '1.23450000\u00a0ZEC',
    );
    expect(spans[0].toPlainText(), '1.2345');
    expect(spans[1].toPlainText(), '0000');
    expect((spans[1] as TextSpan).style?.color, isNotNull);
    expect(find.text('1.23450000\u00a0ZEC'), findsOneWidget);
  });
}
