import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/review_route.dart';
import 'package:seal/ui/slide_to_approve.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    for (final amount in [0, 1, 100000000, 14222500001, 2100000000000000]) {
      testWidgets('exact headline $amount at ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(24),
                child: ReviewActionAmount(action: 'Send', amountZat: amount),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('review-action-amount')),
          findsOneWidget,
        );
        final rect = tester.getRect(
          find.byKey(const ValueKey('review-action-amount')),
        );
        expect(rect.right, lessThanOrEqualTo(viewport.size.width));
        expect(find.byType(EditableText), findsNothing);
      });
    }
  }
  testWidgets('headline measurement matches inherited spacing and bold text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final bold in [false, true]) {
      for (final width in List.generate(40, (index) => 330.0 + index)) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(boldText: bold),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  child: DefaultTextStyle.merge(
                    style: const TextStyle(letterSpacing: 0.25),
                    child: const ReviewActionAmount(
                      action: 'Delegate',
                      amountZat: 12500000,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final text = find.descendant(
          of: find.byType(ReviewActionAmount),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is RichText &&
                widget.text.toPlainText(includeSemanticsLabels: false) ==
                    '0.12500000 ZEC',
          ),
        );
        expect(
          text,
          findsOneWidget,
          reason:
              'width $width: ${find.descendant(of: find.byType(ReviewActionAmount), matching: find.byType(RichText)).evaluate().map((e) => (e.widget as RichText).text.toPlainText(includeSemanticsLabels: false)).toList()}',
        );
        final paragraph = tester.renderObject<RenderParagraph>(text);
        final first = paragraph
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 1),
            )
            .single;
        final unit = paragraph
            .getBoxesForSelection(
              const TextSelection(baseOffset: 11, extentOffset: 14),
            )
            .single;
        expect(
          unit.top,
          lessThan(first.bottom),
          reason: 'The unit must stay with the amount at width $width',
        );
      }
    }
  });
  testWidgets('bar segments preserve exact proportions and visible height', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: ReviewValueBar(
            total: 1000,
            segments: const [
              ReviewValueSegment(
                label: 'Recipient 1',
                amount: 200,
                kind: ReviewSegmentKind.recipient,
              ),
              ReviewValueSegment(
                label: 'Network fee',
                amount: 10,
                kind: ReviewSegmentKind.fee,
              ),
              ReviewValueSegment(
                label: 'Back to you',
                amount: 790,
                kind: ReviewSegmentKind.retained,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byType(TweenAnimationBuilder<double>);
    final segments = find.descendant(of: bar, matching: find.byType(Expanded));
    expect(segments, findsNWidgets(3));
    final rects = segments
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)))
        .toList();
    expect(rects.every((r) => r.height == 8), isTrue);
    expect(rects[0].width / rects[2].width, closeTo(200 / 790, .001));
  });
  for (final brightness in Brightness.values) {
    testWidgets('retained bar and legend stay distinct in ${brightness.name}', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: const Scaffold(
            body: ReviewValueBar(
              total: 100,
              segments: [
                ReviewValueSegment(
                  label: 'To recipient',
                  amount: 60,
                  kind: ReviewSegmentKind.recipient,
                ),
                ReviewValueSegment(
                  label: 'Network fee',
                  amount: 1,
                  kind: ReviewSegmentKind.fee,
                ),
                ReviewValueSegment(
                  label: 'Back to you',
                  amount: 39,
                  kind: ReviewSegmentKind.retained,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ReviewValueBar));
      final swatch = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byKey(const ValueKey('review-legend-swatch-Back to you')),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(
        swatch.color,
        isNot(Theme.of(context).colorScheme.surfaceContainerHighest),
      );
      final barColors = tester
          .widgetList<ColoredBox>(
            find.descendant(
              of: find.byType(TweenAnimationBuilder<double>),
              matching: find.byType(ColoredBox),
            ),
          )
          .map((box) => box.color);
      expect(barColors, contains(swatch.color));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is SizedBox &&
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'review-legend-swatch-',
              ),
        ),
        findsNWidgets(3),
      );
    });
  }

  for (final reduced in [false, true]) {
    testWidgets(
      'decorative route follows and cancels intent, reduced=$reduced',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduced);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final progress = ValueNotifier<double>(0);
        addTearDown(progress.dispose);
        var completions = 0;
        var binding = 'a';
        late StateSetter rebuild;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return ReviewMotion(
                  progress: progress,
                  child: Scaffold(
                    body: Column(
                      children: [
                        const ReviewRoute(
                          source: 'Account 0',
                          sourcePool: 'Ironwood',
                          destinations: [
                            ReviewRouteNode(
                              label: 'Recipient',
                              pool: 'Ironwood',
                            ),
                          ],
                        ),
                        SlideToApprove(
                          binding: binding,
                          onCompleted: () => completions++,
                          onProgressChanged: (v) => progress.value = v,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );
        final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
        final track = tester.getRect(
          find.byKey(const ValueKey('slide-to-approve-control')),
        );
        final drag = await tester.startGesture(tester.getCenter(knob));
        await drag.moveBy(Offset(track.width / 2, 0));
        await tester.pump();
        expect(progress.value, greaterThan(.3));
        expect(completions, 0);
        final dynamic painter = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('review-route-path')),
            )
            .painter;
        expect(painter.value, reduced ? 0 : progress.value);
        await drag.up();
        await tester.pumpAndSettle();
        expect(progress.value, 0);
        expect(completions, 0);
        // Rebinding midway cannot authorize the old request or leave a moving dot.
        final second = await tester.startGesture(tester.getCenter(knob));
        await second.moveBy(Offset(track.width / 3, 0));
        await tester.pump();
        rebuild(() => binding = 'b');
        await tester.pump();
        await second.up();
        await tester.pumpAndSettle();
        expect(completions, 0);
        expect(progress.value, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
