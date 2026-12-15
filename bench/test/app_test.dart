import 'package:flutter_test/flutter_test.dart';
import 'package:vaultbench/bench.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('A cold start offers only the public bench', (tester) async {
    await tester.pumpWidget(const BenchApp());
    expect(find.text('Show public account QR'), findsOneWidget);
    expect(find.text('Sign with public fixture'), findsNothing);
  });
  testWidgets('Uppercase alphanumeric frames fit both QR sizes', (
    tester,
  ) async {
    for (final wide in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox.square(
              dimension: 320,
              child: Frame(
                text:
                    'ur:vv-round-request/256-256/${'a' * (wide ? 1240 : 640)}',
                wide: wide,
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }
  });
}
