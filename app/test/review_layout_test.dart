import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/scroll_affordance.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_layout.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final brightness in [Brightness.light, Brightness.dark]) {
    for (final height in [844.0, 600.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'review facts and Details stay reachable at $brightness/$height/$scale',
          (tester) async {
            final scroll = ScrollController();
            addTearDown(scroll.dispose);
            var factsPressed = 0;
            var detailsPressed = 0;
            configureCaptureViewport(tester, (
              name: 'review-layout',
              size: Size(390, height),
              textScale: scale,
              brightness: brightness,
            ), safeArea: true);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: Scaffold(
                  appBar: AppBar(title: const Text('Review payment')),
                  body: ScrollAffordance(
                    controller: scroll,
                    builder: (scroll) => SingleChildScrollView(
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
                            SizedBox(
                              height: 64,
                              child: Text('Public fact ${i + 1}'),
                            ),
                          SizedBox(
                            key: const ValueKey('last-fact'),
                            height: 56,
                            child: TextButton(
                              onPressed: () => factsPressed++,
                              child: const Text('Inspect recipient'),
                            ),
                          ),
                        ],
                        details: ReviewDetailsEntry.transaction(
                          onPressed: () => detailsPressed++,
                        ),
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
            final topFade = find.byKey(const ValueKey('scroll-top-fade'));
            final bottomFade = find.byKey(const ValueKey('scroll-bottom-fade'));
            expect(tester.getSize(bottomFade).height, 32);
            final value = find.byKey(const ValueKey('review-value'));
            final initialTop = tester.getTopLeft(value).dy;
            await tester.ensureVisible(find.text('Inspect recipient'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Inspect recipient'));
            expect(factsPressed, 1);
            expect(tester.getTopLeft(value).dy, lessThan(initialTop));
            expect(find.byType(PinnedHeaderSliver), findsNothing);
            expect(value.hitTestable(), findsNothing);
            expect(tester.getSize(topFade).height, 24);
            expect(find.byType(CompositedTransformTarget), findsNothing);
            expect(find.byType(CompositedTransformFollower), findsNothing);
            final entry = find.byType(DetailsLink);
            await tester.ensureVisible(entry);
            await tester.pumpAndSettle();
            expect(
              tester.getTopLeft(entry).dy -
                  tester
                      .getBottomLeft(find.byKey(const ValueKey('last-fact')))
                      .dy,
              24,
            );
            final subtitle = find.text('Pools, inputs, outputs, expiry');
            final title = find.text('Transaction details');
            expect(
              tester.getTopLeft(subtitle).dy,
              greaterThanOrEqualTo(tester.getBottomLeft(title).dy),
            );
            expect(
              tester.getCenter(subtitle).dx,
              closeTo(tester.getCenter(entry).dx, 0.5),
            );
            await tester.tap(subtitle);
            expect(detailsPressed, 1);
            await tester.tap(title);
            expect(detailsPressed, 2);
            expect(scroll.positions, hasLength(1));
            scroll.jumpTo(0);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
            // The layout borrows, and never disposes, the screen's scroll owner.
            scroll.addListener(() {});
          },
        );
      }
    }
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
    testWidgets('payment title fits bold text at scale $scale', (tester) async {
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
                title: const Text('Review payment'),
              ),
              body: const Text('Native decision facts'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final header = tester.getRect(find.byType(AppBar));
      expect(find.text('Experimental'), findsNothing);
      for (final label in ['Review payment']) {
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
      expect(
        tester.getTopLeft(find.text('Native decision facts')).dy,
        greaterThanOrEqualTo(header.bottom),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
