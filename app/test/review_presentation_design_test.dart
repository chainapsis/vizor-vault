import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/features/signing/review/review_action_amount.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart' show Dock;

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets('pool disclosure excludes change from the recipient count', (
    tester,
  ) async {
    final facts = spendReviewFields('three-mixed-recipients');
    facts['schema_version'] = 1;
    facts['quantum_safe_inputs'] = <Object>[];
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

          onBack: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Transparent addresses and amounts, along with amounts moving between pools, are public. All recipient addresses stay private.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('for this vault and'), findsNothing);
    expect(find.text('Stays shielded'), findsNothing);
    expect(find.byType(EditableText), findsNothing);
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
        for (final inset in [VaultSpace.page]) {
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
                      bottomNavigationBar: Dock(
                        children: [
                          SlideToApprove(
                            binding: 'public-numeric-layout-control',
                            label: 'Slide to send $expected TAZ',
                            onCompleted: () {},
                          ),
                        ],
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
              final dock = tester.getRect(find.byType(Dock));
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
}
