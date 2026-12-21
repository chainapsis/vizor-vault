import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/features/setup/widgets/recovery_word_stack.dart';

void main() {
  testWidgets(
    'rapid ordinal reversal retains one input client and retirement wins over motion',
    (tester) async {
      final position = ValueNotifier(1);
      final reduceMotion = ValueNotifier(false);
      final prefix = VaultPasswordController.recoveryWord();
      final focus = FocusNode();
      addTearDown(() {
        position.dispose();
        reduceMotion.dispose();
        prefix.dispose();
        focus.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: ValueListenableBuilder<bool>(
                  valueListenable: reduceMotion,
                  builder: (context, reduced, _) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(disableAnimations: reduced),
                    child: ValueListenableBuilder<int>(
                      valueListenable: position,
                      builder: (_, index, _) => RecoveryWordStack(
                        position: index,
                        focus: focus,
                        error: false,
                        child: VaultSecretTextField(
                          label: 'Word $index',
                          semanticLabel: 'Recovery word input',
                          recoveryPosition: index,
                          controller: prefix,
                          focusNode: focus,
                          enabled: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(VaultSecretTextField));
      await tester.pump();
      final element = tester.element(find.byType(VaultSecretTextField));
      final baseline = tester.getRect(find.byType(VaultSecretTextField));
      expect(baseline.height, 68);
      final attaches = tester.testTextInput.log
          .where((entry) => entry.method == 'TextInput.setClient')
          .length;
      tester.testTextInput.enterText('ab');
      await tester.pump();
      position.value = 2;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final advanced = tester.getTopLeft(find.byType(VaultSecretTextField));
      position.value = 1;
      await tester.pump();
      expect(
        tester.getTopLeft(find.byType(VaultSecretTextField)),
        isNot(baseline.topLeft),
      );
      expect(
        tester.getTopLeft(find.byType(VaultSecretTextField)),
        isNot(advanced),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        identical(tester.element(find.byType(VaultSecretTextField)), element),
        isTrue,
      );
      expect(
        tester.testTextInput.log.where(
          (entry) => entry.method == 'TextInput.setClient',
        ),
        hasLength(attaches),
      );
      reduceMotion.value = true;
      await tester.pump();
      expect(tester.getRect(find.byType(VaultSecretTextField)), baseline);
      position.value = 2;
      await tester.pump();
      expect(tester.getRect(find.byType(VaultSecretTextField)), baseline);
      reduceMotion.value = false;
      position.value = 3;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      prefix.retire();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(find.text('ab'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
