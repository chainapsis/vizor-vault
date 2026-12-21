import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

void main() {
  Future<void> mount(WidgetTester tester, VaultPasswordController input) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: VaultSecretTextField(
            label: 'Extra word',
            controller: input,
            enabled: true,
          ),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Extra word'));
    await tester.pump();
  }

  for (final character in ['😀', 'e\u0301', '👩‍💻']) {
    for (final forward in [false, true]) {
      testWidgets(
        'hardware delete forward=$forward preserves $character boundaries',
        (tester) async {
          final input = VaultPasswordController.passphraseAccount();
          await mount(tester, input);
          final raw = 'a${character}b';
          tester.testTextInput.updateEditingValue(
            TextEditingValue(
              text: raw,
              selection: TextSelection.collapsed(
                offset: forward ? 1 : 1 + character.length,
              ),
            ),
          );
          await tester.pump();
          await tester.sendKeyEvent(
            forward ? LogicalKeyboardKey.delete : LogicalKeyboardKey.backspace,
          );
          await tester.pump();
          final bytes = input.takeBytes();
          expect(bytes, utf8.encode('ab'));
          bytes.fillRange(0, bytes.length, 0);
          await tester.pumpWidget(const SizedBox.shrink());
          input.dispose();
        },
      );
    }
  }

  for (final selection in [
    const TextSelection(baseOffset: 1, extentOffset: 2),
    const TextSelection.collapsed(offset: 2),
  ]) {
    for (final key in [
      LogicalKeyboardKey.backspace,
      LogicalKeyboardKey.delete,
    ]) {
      testWidgets(
        'hardware deletion expands partial Unicode selection $selection $key',
        (tester) async {
          final input = VaultPasswordController.passphraseAccount();
          await mount(tester, input);
          tester.testTextInput.updateEditingValue(
            TextEditingValue(text: 'a😀b', selection: selection),
          );
          await tester.pump();
          await tester.sendKeyEvent(key);
          await tester.pump();
          final bytes = input.takeBytes();
          expect(bytes, utf8.encode('ab'));
          bytes.fillRange(0, bytes.length, 0);
          await tester.pumpWidget(const SizedBox.shrink());
          input.dispose();
        },
      );
    }
  }

  testWidgets(
    'extra word preserves raw Unicode and spaces while excluding the value',
    (tester) async {
      final input = VaultPasswordController.passphraseAccount();
      final semantics = tester.ensureSemantics();
      await mount(tester, input);
      const raw = ' Public\u00a0Fixture\u0301 ';
      tester.testTextInput.enterText(raw);
      await tester.pump();
      expect(input.hasSpaceWarning, isTrue);
      expect(input.passphraseAccountWithinLimit, isTrue);
      expect(find.bySemanticsLabel(raw), findsNothing);
      expect(tester.testTextInput.setClientArgs!['obscureText'], isTrue);
      expect(tester.testTextInput.setClientArgs!['enableSuggestions'], isFalse);
      final bytes = input.takeBytes();
      expect(bytes, utf8.encode(raw));
      bytes.fillRange(0, bytes.length, 0);
      expect(input.isEmpty, isTrue);
      expect(() => input.takeBytes(), throwsStateError);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
      input.dispose();
    },
  );

  testWidgets('raw UTF8 byte bound and active composition block submission', (
    tester,
  ) async {
    final input = VaultPasswordController.passphraseAccount();
    await mount(tester, input);
    final raw = List.filled(65, '\u{1f600}').join();
    tester.testTextInput.enterText(raw);
    await tester.pump();
    expect(input.passphraseAccountWithinLimit, isFalse);
    expect(() => input.takeBytes(), throwsStateError);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'public',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 0, end: 6),
      ),
    );
    await tester.pump();
    expect(input.isComposing, isTrue);
    expect(() => input.takeBytes(), throwsStateError);
    tester.testTextInput.enterText(List.filled(64, '\u{1f600}').join());
    await tester.pump();
    expect(input.passphraseAccountWithinLimit, isTrue);
    final bytes = input.takeBytes();
    expect(bytes.length, 256);
    bytes.fillRange(0, bytes.length, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    input.dispose();
  });
}
