import 'package:flutter/material.dart';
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
