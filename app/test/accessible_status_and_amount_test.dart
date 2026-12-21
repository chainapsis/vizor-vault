import 'package:vizor_vault/core/design/widgets/vault_result.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_status_title.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: MediaQuery(
    data: const MediaQueryData(
      size: Size(320, 740),
      textScaler: TextScaler.linear(2),
    ),
    child: Scaffold(
      body: Center(child: SizedBox(width: 248, child: child)),
    ),
  ),
);

RenderParagraph paragraph(WidgetTester tester, Finder parent) =>
    tester.renderObject(
      find.descendant(of: parent, matching: find.byType(RichText)).first,
    );

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets(
    'only status titles cap scaling; body and button keep system size',
    (t) async {
      await t.pumpWidget(
        host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const VaultStatusTitle('Remove this vault?'),
              const Text('Body', style: TextStyle(fontSize: 15)),
              TextButton(
                onPressed: () {},
                child: const Text('Action', style: TextStyle(fontSize: 16)),
              ),
            ],
          ),
        ),
      );
      final title = paragraph(t, find.byType(VaultStatusTitle));
      expect(title.textScaler.scale(28), 42);
      expect(
        t.renderObject<RenderParagraph>(find.text('Body')).textScaler.scale(15),
        30,
      );
      expect(
        t
            .renderObject<RenderParagraph>(find.text('Action'))
            .textScaler
            .scale(16),
        32,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'support navigation exposes an accessible link and opens unchanged details',
    (t) async {
      final semantics = t.ensureSemantics();
      try {
        await t.pumpWidget(
          host(
            VaultResult.embedded(
              icon: VaultGlyph.info,
              title: 'Viewing stopped',
              actions: [
                TextButton(onPressed: () {}, child: const Text('Close')),
              ],
              supportDetails: const Text('Code: IOS-K03'),
            ),
          ),
        );
        final row = vaultControl(VaultSemanticIds.reviewSupportDetails);
        expect(row.hitTestable(), findsOneWidget);
        expect(
          find.ancestor(of: row, matching: find.byType(VaultSurface)),
          findsNothing,
        );
        expect(
          find.ancestor(of: row, matching: find.byType(VaultSupportActions)),
          findsOneWidget,
        );
        final button = find.descendant(
          of: row,
          matching: find.byType(TextButton),
        );
        final data = t.getSemantics(button).getSemanticsData();
        expect(data.label, 'Details for support');
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(t.getSize(row).height, greaterThanOrEqualTo(44));
        expect(find.text('Code: IOS-K03'), findsNothing);
        await t.tap(row);
        await t.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.text('Code: IOS-K03'), findsOneWidget);
        expect(t.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
