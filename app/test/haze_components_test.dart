import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/review.dart' show formatZat;
import 'package:seal/ui/haze_components.dart';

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

  test('canonical amount formatting keeps exact significant digits only', () {
    for (final MapEntry(key: amount, value: expected) in vectors.entries) {
      expect(formatZat(amount), '$expected ZEC', reason: '$amount zat');
      expect(splitZat(amount), (
        significant: expected,
        trailing: '',
      ), reason: '$amount zat');
    }
    expect(() => formatZat(-1), throwsFormatException);
    expect(() => splitZat(-1), throwsFormatException);
  });

  testWidgets('amount spans do not reintroduce faint fractional padding', (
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

    expect(spans, hasLength(2));
    expect(spans.map((span) => span.toPlainText()).join(), '1.2345 ZEC');
    expect(find.text('1.2345 ZEC'), findsOneWidget);
  });
}
