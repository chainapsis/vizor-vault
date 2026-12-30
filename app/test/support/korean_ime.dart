import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> composeHangul(
  WidgetTester tester,
  TextEditingValue Function() current,
) async {
  final input = tester.testTextInput;
  final start = input.log.length;
  for (final (text, base) in const [
    ('ㅎ', 0),
    ('하', 0),
    ('한', 0),
    ('한ㄱ', 1),
    ('한글', 1),
    ('한글', -1),
  ]) {
    final value = TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: text.length,
        extentOffset: text.length,
        affinity: TextAffinity.upstream,
        isDirectional: true,
      ),
      composing: base < 0
          ? TextRange.empty
          : TextRange(start: base, end: text.length),
    );
    input.updateEditingValue(value);
    await tester.pump();
    expect(
      input.log
          .skip(start)
          .where((call) => call.method == 'TextInput.setEditingState'),
      isEmpty,
      reason: 'The IME owns the composing text at $text',
    );
    expect(current(), value);
  }
}
