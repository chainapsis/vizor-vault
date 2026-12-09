import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/features/setup/state/recovery_input_draft.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '$platform recovery prefix is visible but value semantics stay empty',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final semantics = tester.ensureSemantics();
        final draft = RecoveryInputDraft();
        addTearDown(draft.dispose);
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: draft,
                  builder: (_, _) => VaultSecretTextField(
                    label: 'Word ${draft.count + 1}',
                    recoveryPosition: draft.count + 1,
                    semanticLabel: 'Recovery word input',
                    controller: draft.prefix,
                    enabled: true,
                    onSubmitted: draft.acceptTypedWord,
                    onEmptyBackspace: draft.previous,
                    textInputAction: TextInputAction.next,
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.bySemanticsLabel('Recovery word input'));
          await tester.pump();
          tester.testTextInput.enterText('abando');
          await tester.pump();
          expect(find.text('abando'), findsOneWidget);
          final data = tester
              .getSemantics(find.bySemanticsLabel('Recovery word input'))
              .getSemanticsData();
          expect(data.value, isEmpty);
          expect(find.byIcon(VaultIcons.eye), findsNothing);
          expect(
            tester.testTextInput.setClientArgs!['enableSuggestions'],
            isFalse,
          );
          expect(
            tester
                .testTextInput
                .setClientArgs!['enableIMEPersonalizedLearning'],
            isFalse,
          );
          expect(
            tester.testTextInput.setClientArgs!['obscureText'],
            platform == TargetPlatform.iOS,
          );
          tester.testTextInput.enterText('abando ');
          await tester.pump();
          expect(draft.count, 1);
          expect(find.text('2'), findsOneWidget);
          tester.testTextInput.enterText('ability');
          await tester.testTextInput.receiveAction(TextInputAction.next);
          await tester.pump();
          expect(draft.count, 2);
          tester.testTextInput.enterText('ABC');
          await tester.pump();
          expect(draft.prefix.isEmpty, isTrue);
          expect(tester.testTextInput.editingState!['text'], isEmpty);
          draft.retire();
          await tester.pump();
          expect(tester.testTextInput.hasAnyClients, isFalse);
          expect(find.text('ability'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
