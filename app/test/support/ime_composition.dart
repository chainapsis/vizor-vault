import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

typedef ImeCompositionStep = (String text, int composingStart);

const hangulSequence = <ImeCompositionStep>[
  ('ㅎ', 0),
  ('하', 0),
  ('한', 0),
  ('한ㄱ', 1),
  ('한글', 1),
  ('한글', -1),
];

const japaneseSequence = <ImeCompositionStep>[
  ('に', 0),
  ('にほ', 0),
  ('にほん', 0),
  ('日本', 0),
  ('日本', -1),
];

const chineseSequence = <ImeCompositionStep>[
  ('z', 0),
  ('zh', 0),
  ('zho', 0),
  ('中', 0),
  ('中w', 1),
  ('中文', 1),
  ('中文', -1),
];

const accentedSequence = <ImeCompositionStep>[
  ('´', 0),
  ('é', 0),
  ('é', -1),
  ('é´', 1),
  ('éá', 1),
  ('éá', -1),
];

Future<void> composeImeSequence(
  WidgetTester tester,
  TextEditingValue Function() current,
  List<ImeCompositionStep> steps,
) async {
  final input = tester.testTextInput;
  final start = input.log.length;
  for (final (text, base) in steps) {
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
