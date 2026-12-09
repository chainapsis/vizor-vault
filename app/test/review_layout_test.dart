import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_details_sheet.dart';
import 'package:vizor_vault/features/signing/review/review_layout.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'review facts and Details stay reachable at text scale $scale',
      (tester) async {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var factsPressed = 0;
        var detailsPressed = 0;
        configureCaptureViewport(tester, (
          name: 'review-layout',
          size: const Size(390, 844),
          textScale: scale,
          brightness: Brightness.light,
        ), safeArea: true);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              appBar: AppBar(title: const Text('Review payment')),
              body: SigningReviewViewport(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
                child: SigningReviewLayout(
                  value: const SizedBox(
                    key: ValueKey('review-value'),
                    height: 160,
                    child: Center(child: Text('1.25 ZEC')),
                  ),
                  keyRows: [
                    for (var i = 0; i < 15; i++)
                      SizedBox(height: 64, child: Text('Public fact ${i + 1}')),
                    SizedBox(
                      key: const ValueKey('last-fact'),
                      height: 56,
                      child: TextButton(
                        onPressed: () => factsPressed++,
                        child: const Text('Inspect recipient'),
                      ),
                    ),
                  ],
                  details: ReviewDetailsEntry(
                    onPressed: () => detailsPressed++,
                  ),
                ),
              ),
              bottomNavigationBar: const SafeArea(
                child: SizedBox(height: 64, child: Text('Approval dock')),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final value = find.byKey(const ValueKey('review-value'));
        final initialTop = tester.getTopLeft(value).dy;
        await tester.ensureVisible(find.text('Inspect recipient'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Inspect recipient'));
        expect(factsPressed, 1);
        if (scale == 1) {
          expect(tester.getTopLeft(value).dy, lessThanOrEqualTo(initialTop));
          expect(tester.getTopLeft(value).dy, greaterThanOrEqualTo(0));
          expect(find.byType(PinnedHeaderSliver), findsOneWidget);
        } else {
          expect(find.byType(PinnedHeaderSliver), findsNothing);
          expect(value.hitTestable(), findsNothing);
        }
        final entry = find.byType(DetailsLink);
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(entry).dy -
              tester.getBottomLeft(find.byKey(const ValueKey('last-fact'))).dy,
          24,
        );
        await tester.tap(find.text('Transaction details'));
        expect(detailsPressed, 1);
        expect(scroll.positions, hasLength(1));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        // The layout borrows, and never disposes, the screen's scroll owner.
        scroll.addListener(() {});
      },
    );
  }

  testWidgets('review regions embed in a read-only parent without overflow', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SigningReviewLayout(
              value: const Text('Public aggregate'),
              keyRows: [
                for (var i = 0; i < 20; i++)
                  const SizedBox(height: 48, child: Text('Native fact')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Native fact'), findsNWidgets(20));
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('Experimental title fits bold text at scale $scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: '320-bold',
        size: const Size(320, 740),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(boldText: true),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              appBar: vaultAppBar(
                context,
                leadingWidth: 68,
                title: reviewTitleWithExperimental(
                  context,
                  'Review one-time payment',
                  availableWidth: MediaQuery.sizeOf(context).width - 136,
                ),
              ),
              body: const Text('Native decision facts'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final header = tester.getRect(find.byType(AppBar));
      final tag = tester.getRect(find.text('Experimental'));
      for (final label in ['Review one-time payment', 'Experimental']) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(label),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(paragraph.textScaler.scale(16), closeTo(scale * 16, .01));
        for (final box in paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length),
        )) {
          expect(box.right, lessThanOrEqualTo(paragraph.size.width + .01));
          expect(box.bottom, lessThanOrEqualTo(paragraph.size.height + .01));
        }
      }
      expect(header.contains(tag.topLeft), isTrue);
      expect(header.contains(tag.bottomRight), isTrue);
      expect(
        tester.getTopLeft(find.text('Native decision facts')).dy,
        greaterThanOrEqualTo(header.bottom),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('full-height Details returns to its underlying review', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: 'details-sheet',
      size: const Size(390, 844),
      textScale: 1,
      brightness: Brightness.light,
    ), safeArea: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                reviewDetailsSheetRoute(
                  context,
                  (sheetContext) => Scaffold(
                    appBar: AppBar(title: const Text('Transaction details')),
                    body: const Text('Immutable public facts'),
                    bottomNavigationBar: TextButton(
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: const Text('Back to review'),
                    ),
                  ),
                ),
              ),
              child: const Text('Open review Details'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open review Details'));
    await tester.pumpAndSettle();
    final bounds = tester.getRect(find.byType(BottomSheet));
    expect(bounds.top, 47);
    expect(bounds.bottom, 844);
    expect(find.text('Immutable public facts'), findsOneWidget);
    await tester.tap(find.text('Back to review'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Open review Details'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
