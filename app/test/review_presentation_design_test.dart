import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/review/transparent_operation_review.dart';
import 'package:vizor_vault/features/signing/review/transparent_operation_review_body.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';

import 'support/approval_gesture.dart';
import 'support/design_capture.dart';
import 'support/transparent_operation_fixtures.dart';
import 'support/spend_review_fixtures.dart';

import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets('pool disclosure counts positive owned transparent output', (
    tester,
  ) async {
    final facts = spendReviewFields('three-mixed-recipients');
    facts['schema_version'] = 3;
    facts['transparent_inputs'] = <Object>[];
    final outputs = facts['outputs'] as List;
    final transparent = outputs.cast<Map<String, dynamic>>().singleWhere(
      (output) => output['pool'] == 'transparent',
    );
    transparent['role'] = 'owned_internal';
    facts['external_payment_zat'] = 350000;
    facts['external_debit_zat'] = 360000;
    final review = SpendReview.fromVerifiedFacts(facts);
    expect(review.transparentInputs, isEmpty);
    expect(
      review.paymentDestinations.every(
        (output) => output.pool != SpendPool.transparent,
      ),
      isTrue,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PaymentDetailsScreen(
          review: review,
          account: 'Public fixture vault',
          moreDetails: const SizedBox.shrink(),
          onBack: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 output is transparent'), findsOneWidget);
    expect(find.text('Stays shielded'), findsNothing);
    expect(find.byType(EditableText), findsNothing);
  });

  for (final viewport in captureViewports) {
    testWidgets('route keeps full pool tags readable at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(viewport.brightness),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(20),
              child: ReviewRoute(
                compact: true,
                source: 'Account 0',
                sourcePool: 'Transparent',
                destinations: [
                  ReviewRouteNode(label: 'Account 0', pool: 'Ironwood'),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          ValueKey(
            viewport.textScale == 1
                ? 'review-route-horizontal'
                : 'review-route-stacked',
          ),
        ),
        findsOneWidget,
      );
      for (final pool in ['Transparent', 'Ironwood']) {
        final tag = find.text(pool);
        final paragraph = tester.renderObject<RenderParagraph>(tag);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: pool.length),
        );
        expect(boxes, hasLength(1), reason: '$pool must stay on one line');
        expect(boxes.single.left, greaterThanOrEqualTo(0));
        expect(
          boxes.single.right,
          lessThanOrEqualTo(paragraph.size.width + .5),
          reason: 'Allow the final glyph’s fractional letter spacing',
        );
        final rect = tester.getRect(tag);
        expect(rect.left, greaterThanOrEqualTo(20));
        expect(rect.right, lessThanOrEqualTo(viewport.size.width - 20));
      }
      final routeRect = tester.getRect(find.byType(ReviewRoute));
      final source = tester.getRect(
        find.byKey(const ValueKey('review-route-source-icon')),
      );
      final destination = tester.getRect(
        find.byKey(const ValueKey('review-route-destination-icon-0')),
      );
      final connector = tester.getRect(
        find.byKey(const ValueKey('review-route-path')),
      );
      expect(source.left, routeRect.left);
      expect(destination.right, routeRect.right);
      expect(source.center.dy, destination.center.dy);
      expect(connector.left, greaterThan(source.right));
      expect(connector.right, lessThan(destination.left));
      expect(connector.width, greaterThan(routeRect.width / 2));
      final accounts = find.text('Account 0');
      expect(accounts, findsNWidgets(2));
      final from = tester.getRect(accounts.first);
      final to = tester.getRect(accounts.last);
      final sourceTag = tester.getRect(find.text('Transparent'));
      final destinationTag = tester.getRect(find.text('Ironwood'));
      expect(
        sourceTag.top - from.bottom,
        destinationTag.top - to.bottom,
        reason: 'Both route captions use the same grouping when one tag needs another line',
      );
      if (viewport.textScale == 1) {
        expect(from.top, to.top);
        expect(from.right, lessThan(to.left));
      } else {
        expect(from.bottom, lessThan(to.top));
      }
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('shielding source tag follows the verified input counts', (
    tester,
  ) async {
    for (final shieldedInputs in [0, 1]) {
      final fields = transparentOperationReviewFields('shielding');
      (fields['transactions'] as List).single['shielded_input_count'] =
          shieldedInputs;
      final review = TransparentOperationReview.fromNative(fields);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: TransparentOperationReviewBody(review: review),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final source = tester
          .widget<VerifiedValueFlow>(find.byType(VerifiedValueFlow))
          .facts
          .source;
      expect(source.poolLabel, shieldedInputs == 0 ? 'Transparent' : isNull);
      expect(
        find.text('Transparent'),
        shieldedInputs == 0 ? findsOneWidget : findsNothing,
      );
      expect(source.hasPublicInputs, isTrue);
      expect(tester.takeException(), isNull);
    }
  });
  for (final viewport in captureViewports) {
    for (final (amount, expected) in const [
      (0, '0'),
      (1, '0.00000001'),
      (200000, '0.002'),
      (100000000, '1'),
      (100000001, '1.00000001'),
      (14222500001, '142.22500001'),
      (2099999999999999, '20999999.99999999'),
      (2100000000000000, '21000000'),
    ]) {
      for (final bold in [false, true]) {
        for (final inset in [VaultSpacing.pageInset(viewport.size.width)]) {
          testWidgets(
            'exact headline $amount bold=$bold inset=$inset at ${viewport.name}',
            (tester) async {
              configureCaptureViewport(tester, viewport, safeArea: true);
              final boundaryKey = GlobalKey();
              await tester.pumpWidget(
                MaterialApp(
                  theme: buildAppTheme(viewport.brightness),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(boldText: bold),
                    child: child!,
                  ),
                  home: RepaintBoundary(
                    key: boundaryKey,
                    child: Scaffold(
                      bottomNavigationBar: ReviewApprovalDock(
                        binding: 'public-numeric-layout-control',
                        label: 'Slide to send $expected TAZ',
                        onCompleted: () {},
                        onCancel: () {},
                      ),
                      body: SafeArea(
                        child: SingleChildScrollView(
                          child: Padding(
                            padding: EdgeInsets.all(inset),
                            child: Column(
                              children: [
                                ReviewActionAmount(
                                  action: 'Send',
                                  amountZat: amount,
                                ),
                                ReviewValueBar(
                                  total: amount,
                                  segments: [
                                    ReviewValueSegment(
                                      label: 'Recipients receive',
                                      amount: amount,
                                      kind: ReviewSegmentKind.recipient,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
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
              String visibleText(Finder within) => find
                  .descendant(of: within, matching: find.byType(RichText))
                  .evaluate()
                  .map(
                    (e) => (e.widget as RichText).text.toPlainText(
                      includeSemanticsLabels: false,
                    ),
                  )
                  .join(' ');
              final number = find.byKey(
                const ValueKey('review-headline-number'),
              );
              expect(visibleText(number), '$expected TAZ');
              expect(
                visibleText(find.byType(ReviewValueBar)),
                contains('$expected\u00a0TAZ'),
              );
              expect(
                tester.getRect(find.text('Send')).bottom,
                lessThanOrEqualTo(tester.getRect(number).top),
              );
              expect(
                find.bySemanticsLabel('Send $expected TAZ'),
                findsOneWidget,
              );
              expect(find.byType(EditableText), findsNothing);
              final digits = find.descendant(
                of: number,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is RichText &&
                      widget.text
                          .toPlainText(includeSemanticsLabels: false)
                          .startsWith(expected),
                ),
              );
              expect(digits, findsOneWidget);
              final paragraph = tester.renderObject<RenderParagraph>(digits);
              final boxes = paragraph.getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: expected.length),
              );
              expect(
                boxes,
                hasLength(1),
                reason: 'The complete numeric value is one visual line',
              );
              expect(
                boxes.single.left,
                greaterThanOrEqualTo(-.5),
                reason: 'Selection rectangles include half the negative tracking at the line edge',
              );
              expect(
                paragraph.localToGlobal(Offset(boxes.single.right, 0)).dx,
                lessThanOrEqualTo(rect.right),
                reason: 'Every numeric glyph stays inside the available headline width',
              );
              expect(
                paragraph.localToGlobal(Offset(boxes.single.left, 0)).dx,
                greaterThanOrEqualTo(rect.left - .5),
              );
              final rich = tester.widget<RichText>(digits);
              TextStyle? numericStyle;
              TextStyle? actualUnitStyle;
              void inspectSpan(InlineSpan span, TextStyle inherited) {
                if (span is! TextSpan) return;
                final effective = inherited.merge(span.style);
                if (span.text == expected) numericStyle = effective;
                if (span.text == ' TAZ') actualUnitStyle = effective;
                for (final child in span.children ?? const <InlineSpan>[]) {
                  inspectSpan(child, effective);
                }
              }

              inspectSpan(rich.text, const TextStyle());
              final fontSize = numericStyle!.fontSize!;
              final renderedSize = rich.textScaler.scale(fontSize);
              final unitSize = rich.textScaler.scale(
                actualUnitStyle?.fontSize ??
                    tester.widget<Text>(find.text('TAZ')).style!.fontSize!,
              );
              expect(
                unitSize,
                lessThan(renderedSize),
                reason: 'The medium unit remains subordinate to the headline',
              );
              final unitInline = rich.text
                  .toPlainText(includeSemanticsLabels: false)
                  .endsWith(' TAZ');
              final dock = tester.getRect(find.byType(ReviewApprovalDock));
              expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
              expect(dock.bottom, lessThanOrEqualTo(viewport.size.height));
              expect(
                tester.getRect(number).bottom,
                lessThanOrEqualTo(dock.top),
              );
              await captureDesignSurface(
                tester,
                boundaryKey: boundaryKey,
                scenario: 'numeric-headline-$amount${bold ? '-bold' : ''}',
                viewport: viewport,
                primaryControls: [
                  'Cancel request',
                  'Slide to send $expected TAZ',
                ],
                evidence: {
                  'componentControlOnly': true,
                  'nativeAdmissionEstablished': false,
                  'exactAmount': expected,
                  'boldPreference': bold,
                  'pageInset': inset,
                  'logicalHeadlineSize': fontSize,
                  'renderedHeadlineSize': renderedSize,
                  'renderedUnitSize': unitSize,
                  'numericLineCount': boxes.length,
                  'numericWidth': boxes.single.right - boxes.single.left,
                  'availableWidth': rect.width,
                  'paragraphWidth': paragraph.size.width,
                  'unitInline': unitInline,
                  'dockVisible': true,
                },
              );
            },
          );
        }
      }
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
                    '0.125 TAZ',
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
              const TextSelection(baseOffset: 6, extentOffset: 9),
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
        final finalDrag = await dragApprovalPastVisualTrack(tester);
        expect(completions, 0);
        await finalDrag.up();
        await tester.pumpAndSettle();
        expect(completions, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
