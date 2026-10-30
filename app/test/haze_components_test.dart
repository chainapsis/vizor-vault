import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart' show formatZat;
import 'package:vault/ui/haze_components.dart';

void main() {
  const vectors = <int, String>{
    0: '0',
    1: '0.00000001',
    10: '0.0000001',
    20000: '0.0002',
    1250000: '0.0125',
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

  testWidgets('amount spans omit insignificant trailing zeros', (tester) async {
    const displayed = <int, String>{
      0: '0',
      20000: '0.0002',
      1250000: '0.0125',
      100000000: '1',
    };
    for (final MapEntry(key: amount, value: expected) in displayed.entries) {
      late List<InlineSpan> spans;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              spans = hazeAmountSpans(context, amount);
              return Text.rich(TextSpan(children: spans));
            },
          ),
        ),
      );

      expect(spans, hasLength(2), reason: '$amount zat');
      expect(
        spans.map((span) => span.toPlainText()).join(),
        '$expected\u00a0ZEC',
        reason: '$amount zat',
      );
      expect(spans[0].toPlainText(), expected, reason: '$amount zat');
      expect(spans[1].toPlainText(), '\u00a0ZEC', reason: '$amount zat');
      expect(find.text('$expected\u00a0ZEC'), findsOneWidget);
    }
  });
}
