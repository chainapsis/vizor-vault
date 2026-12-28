import 'dart:ui' show SemanticsAction;

import 'package:flutter/semantics.dart' show SemanticsData;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart' as task;
import 'package:vizor_vault/core/design/widgets/vault_result.dart';

// Regression from the independent review: inspect the focusable button node,
// not an ancestor carrying only an expanded flag.
void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('inline support announces expansion on its button $platform', (
      t,
    ) async {
      final handle = t.ensureSemantics();
      try {
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => task.showVaultSheet<void>(
                    context,
                    builder: (_, close) => VaultResult(
                      variant: VaultResultVariant.notice,
                      title: 'Public notice',
                      detail: 'A public diagnostic is available.',
                      supportDetails: const Text('Public diagnostic TEST-01'),
                      primaryAction: VaultResultAction(
                        label: 'Continue',
                        onPressed: close,
                      ),
                      onClose: close,
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('Open'));
        await t.pumpAndSettle();
        SemanticsData button() => t
            .getSemantics(find.text(ScreenCopy.detailsForSupport))
            .getSemanticsData();
        void expectExpanded(bool expanded) {
          final data = button();
          expect(data.label, ScreenCopy.detailsForSupport);
          expect(data.flagsCollection.isButton, isTrue);
          expect(data.hasAction(SemanticsAction.tap), isTrue);
          expect(data.flagsCollection.isExpanded.toBoolOrNull(), expanded);
        }

        expect(find.text('Public diagnostic TEST-01'), findsNothing);
        expectExpanded(false);
        await t.tap(find.text(ScreenCopy.detailsForSupport));
        await t.pumpAndSettle();
        expect(find.text('Public diagnostic TEST-01'), findsOneWidget);
        expectExpanded(true);
        expect(find.byType(BottomSheet), findsOneWidget);
        await t.tap(find.text(ScreenCopy.detailsForSupport));
        await t.pumpAndSettle();
        expect(find.text('Public diagnostic TEST-01'), findsNothing);
        expectExpanded(false);
      } finally {
        handle.dispose();
      }
    });
  }

  testWidgets('page support toggles inline with expanded semantics', (t) async {
    final handle = t.ensureSemantics();
    try {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const Scaffold(
            body: task.VaultSupportDetails(details: Text('Public diagnostic')),
          ),
        ),
      );
      final data = t
          .getSemantics(find.text(ScreenCopy.detailsForSupport))
          .getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isExpanded.toBoolOrNull(), isFalse);
      await t.tap(find.text(ScreenCopy.detailsForSupport));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Public diagnostic'), findsOneWidget);
      expect(
        t
            .getSemantics(find.text(ScreenCopy.detailsForSupport))
            .getSemanticsData()
            .flagsCollection
            .isExpanded
            .toBoolOrNull(),
        isTrue,
      );
      await t.tap(find.text(ScreenCopy.detailsForSupport));
      await t.pumpAndSettle();
      expect(find.text('Public diagnostic'), findsNothing);
    } finally {
      handle.dispose();
    }
  });
}
