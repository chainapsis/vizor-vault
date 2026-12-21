import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/disclosure_row.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart'
    show VaultRowPress;

import 'support/design_capture.dart';
import 'support/vault_icon_finders.dart';

import 'package:vizor_vault/core/design/theme/tokens.dart';

Widget host(
  Widget child, {
  Brightness brightness = Brightness.light,
  double scale = 1,
  bool reduced = false,
}) => MaterialApp(
  theme: buildAppTheme(brightness),
  home: MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(scale),
      disableAnimations: reduced,
    ),
    child: Scaffold(
      body: Center(child: SizedBox(width: 288, child: child)),
    ),
  ),
);

void main() {
  setUpAll(loadCaptureFonts);

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('disclosure type, bounds and semantics $brightness $scale', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            host(
              const VaultDisclosureRow(
                label: 'A reason',
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [Text('An answer')],
              ),
              brightness: brightness,
              scale: scale,
            ),
          );
          final tile = tester.widget<VaultDisclosureRow>(
            find.byType(VaultDisclosureRow),
          );
          expect(find.byType(VaultRowPress), findsOneWidget);
          expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
          expect(
            tile.childrenPadding,
            const EdgeInsetsDirectional.only(end: 28, bottom: 14),
          );
          final title = tester.widget<Text>(find.text('A reason'));
          expect(title.style!.fontSize, 16);
          expect(title.style!.height, 22 / 16);
          expect(title.style!.fontWeight, FontWeight.w400);
          expect(
            tester.getSize(find.byType(ListTile)).height,
            scale == 1 ? 48 : 68,
          );
          final icon = tester.widget<VaultIcon>(
            findVaultIcon(VaultGlyph.chevronDown),
          );
          expect(icon.size, 16);
          expect(icon.color, const Color(0xFF858686));
          expect(find.byIcon(Icons.expand_more), findsNothing);
          expect(find.text('An answer'), findsNothing);
          final closedHint = tester
              .getSemantics(find.bySemanticsLabel('A reason'))
              .getSemanticsData()
              .hint;
          expect(closedHint, isNotEmpty);
          await tester.tap(find.text('A reason'));
          await tester.pumpAndSettle();
          expect(
            tester.widget<Text>(find.text('A reason')).style!.fontWeight,
            FontWeight.w500,
          );
          final expandedHint = tester
              .getSemantics(find.bySemanticsLabel('A reason'))
              .getSemanticsData()
              .hint;
          expect(expandedHint, isNotEmpty);
          expect(expandedHint, isNot(closedHint));
          final answer = DefaultTextStyle.of(
            tester.element(find.text('An answer')),
          ).style;
          expect(answer.fontSize, 16);
          expect(answer.height, 22 / 16);
          expect(
            answer.color,
            brightness == Brightness.dark
                ? VaultColors.dark.inkSecondary
                : VaultColors.light.inkSecondary,
          );
          final body = tester.getRect(find.text('An answer'));
          final row = tester.getRect(find.byType(VaultDisclosureRow));
          expect(row.right - body.right, 28);
          expect(row.bottom - body.bottom, 14);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  for (final reduced in [false, true]) {
    testWidgets(
      'disclosure uses 200/140 motion, instant when reduced=$reduced',
      (tester) async {
        await tester.pumpWidget(
          host(
            const VaultDisclosureRow(
              label: 'A reason',
              children: [Text('An answer')],
            ),
            reduced: reduced,
          ),
        );
        final tile = tester.widget<Expansible>(find.byType(Expansible));
        expect(
          tile.animationStyle!.duration,
          Duration(milliseconds: reduced ? 0 : 200),
        );
        expect(
          tile.animationStyle!.reverseDuration,
          Duration(milliseconds: reduced ? 0 : 140),
        );
        final arrow = find.byKey(const ValueKey('vault-disclosure-chevron'));
        final rotation = find.descendant(
          of: arrow,
          matching: find.byType(RotationTransition),
        );
        await tester.tap(find.text('A reason'));
        await tester.pump();
        expect(
          tester.widget<AnimatedRotation>(arrow).duration,
          Duration(milliseconds: reduced ? 0 : 200),
        );
        if (!reduced) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            tester.widget<RotationTransition>(rotation).turns.value,
            allOf(greaterThan(0), lessThan(.5)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(tester.widget<RotationTransition>(rotation).turns.value, .5);
        await tester.tap(find.text('A reason'));
        await tester.pump();
        expect(
          tester.widget<AnimatedRotation>(arrow).duration,
          Duration(milliseconds: reduced ? 0 : 140),
        );
        if (!reduced) {
          await tester.pump(const Duration(milliseconds: 70));
          expect(
            tester.widget<RotationTransition>(rotation).turns.value,
            allOf(greaterThan(0), lessThan(.5)),
          );
          await tester.pump(const Duration(milliseconds: 70));
        }
        expect(tester.widget<RotationTransition>(rotation).turns.value, 0);
        await tester.pumpAndSettle();
        expect(find.text('An answer'), findsNothing);
      },
    );
  }

  testWidgets(
    'title override preserves existing technical title/body and tile geometry',
    (tester) async {
      const title = Text(
        'Existing title',
        style: TextStyle(
          fontSize: 15,
          height: 22 / 15,
          fontWeight: FontWeight.w500,
        ),
      );
      const body = Text('Exact original content');
      await tester.pumpWidget(
        host(
          const ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            title: title,
            children: [body],
          ),
        ),
      );
      final original = tester.getRect(find.byType(ListTile));
      await tester.pumpWidget(
        host(
          const VaultDisclosureRow(
            title: title,
            childrenPadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [body],
          ),
        ),
      );
      expect(tester.getRect(find.byType(ListTile)), original);
      final tile = tester.widget<VaultDisclosureRow>(
        find.byType(VaultDisclosureRow),
      );
      expect(identical(tile.title, title), isTrue);
      expect(identical(tile.children.single, body), isTrue);
      expect(tile.tilePadding, EdgeInsets.zero);
      expect(tile.childrenPadding, EdgeInsets.zero);
      await tester.tap(find.text('Existing title'));
      await tester.pumpAndSettle();
      expect(find.text('Exact original content'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('Existing title')).style!.fontWeight,
        FontWeight.w500,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'expanding below the fold brings the content into view, reduced=$reduced',
      (tester) async {
        tester.view.physicalSize = const Size(390, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Widget page(List<Widget> children) => host(
          ListView(
            children: [
              const SizedBox(height: 540),
              VaultDisclosureRow(label: 'A reason', children: children),
            ],
          ),
          reduced: reduced,
        );
        await tester.pumpWidget(
          page(const [SizedBox(height: 200, child: Text('An answer'))]),
        );
        await tester.tap(find.text('A reason'));
        await tester.pumpAndSettle();
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        expect(position.pixels, greaterThan(0));
        expect(
          tester.getRect(find.byType(VaultDisclosureRow)).bottom,
          lessThanOrEqualTo(600),
        );
        expect(
          tester.getRect(find.text('A reason')).top,
          greaterThanOrEqualTo(0),
        );

        await tester.tap(find.text('A reason'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          page(const [SizedBox(height: 900, child: Text('An answer'))]),
        );
        position.jumpTo(0);
        await tester.pump();
        await tester.tap(find.text('A reason'));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(find.byType(VaultDisclosureRow)).top,
          moreOrLessEquals(0, epsilon: 1),
          reason: 'Taller content keeps its header at the top edge.',
        );
      },
    );
  }

  testWidgets('expanding content that already fits does not scroll', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        ListView(
          children: const [
            VaultDisclosureRow(
              label: 'A reason',
              children: [Text('An answer')],
            ),
            SizedBox(height: 2000),
          ],
        ),
      ),
    );
    await tester.tap(find.text('A reason'));
    await tester.pumpAndSettle();
    expect(find.text('An answer'), findsOneWidget);
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      0,
    );
  });
}
