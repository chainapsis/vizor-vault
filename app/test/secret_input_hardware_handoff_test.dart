import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final (name, create) in [
      ('password', VaultPasswordController.new),
      ('extra word', VaultPasswordController.passphraseAccount),
    ]) {
      testWidgets('$platform $name gives the platform a usable empty cursor', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final input = create(), focus = FocusNode();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: Scaffold(
              body: VaultSecretTextField(
                label: 'Public input purpose',
                controller: input,
                focusNode: focus,
                enabled: true,
              ),
            ),
          ),
        );
        Future<void> focusInput() async {
          await tester.tap(find.bySemanticsLabel('Public input purpose'));
          await tester.pump();
          expect(focus.hasFocus, isTrue);
          expect(tester.testTextInput.hasAnyClients, isTrue);
        }

        void expectEmptyCursor() {
          final state = tester.testTextInput.editingState!;
          expect(state['text'], isEmpty);
          // Android's InputConnectionAdaptor rejects printable hardware keys
          // when either selection offset is negative. This checks the actual
          // TextInput handoff, not a test-injected editing value.
          expect(state['selectionBase'], 0);
          expect(state['selectionExtent'], 0);
        }

        await focusInput();
        expectEmptyCursor();
        tester.testTextInput.enterText('PublicFixture1!');
        await tester.pump();
        input.clear();
        await tester.pump();
        expectEmptyCursor();
        focus.unfocus();
        await tester.pump();
        await focusInput();
        expectEmptyCursor();
        await tester.pumpWidget(const SizedBox.shrink());
        input.dispose();
        focus.dispose();
      });
    }
  }
}
