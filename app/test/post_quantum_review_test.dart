import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';
import 'support/product_review_harness.dart';

/// Payments from Ironwood to post-quantum addresses: the own-address label on
/// the review's recipient card, and the post-quantum type in details, where
/// the product opens its own page rather than the review's details widget.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  const viewports = <CaptureViewport>[
    (
      name: '390-light',
      size: Size(390, 844),
      textScale: 1,
      brightness: Brightness.light,
    ),
    (
      name: '390-dark',
      size: Size(390, 844),
      textScale: 1,
      brightness: Brightness.dark,
    ),
    (
      name: '320-200-light',
      size: Size(320, 740),
      textScale: 2,
      brightness: Brightness.light,
    ),
  ];

  /// The review as the product shows it: title bar, scrolling body, approval
  /// dock. Details opens the product details page, as the product does.
  Future<String> pumpReview(
    WidgetTester tester,
    GlobalKey boundary,
    String scenario,
    CaptureViewport viewport,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    configureCaptureViewport(
      tester,
      viewport,
      safeArea: true,
      devicePixelRatio: 3,
    );
    await pumpProductReview(
      tester,
      productSpendRound(scenario),
      brightness: viewport.brightness,
      boundary: boundary,
    );
    return tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label;
  }

  Future<void> openDetails(WidgetTester tester) async {
    await openProductReviewDetails(tester);
    expect(find.byType(PaymentDetailsScreen), findsOneWidget);
  }

  Iterable<ReviewInputAddressKind> detailBadges(WidgetTester tester) => tester
      .widgetList<ReviewInputAddressBadge>(
        find.descendant(
          of: find.byType(PaymentDetailsScreen),
          matching: find.byType(ReviewInputAddressBadge),
        ),
      )
      .map((badge) => badge.kind);

  for (final viewport in viewports) {
    for (final scenario in ['post-quantum-own', 'post-quantum-external']) {
      final own = scenario == 'post-quantum-own';
      testWidgets('$scenario review and details at ${viewport.name}', (
        tester,
      ) async {
        final boundary = GlobalKey();
        final review = spendReviewFixture(scenario);
        expect(review.payments.single.role, switch (own) {
          true => SpendOutputRole.claimedOwnPayment,
          false => SpendOutputRole.externalPayment,
        });
        final approval = await pumpReview(tester, boundary, scenario, viewport);

        // The own card names the address as ours where the external one
        // names its type; nothing is added above the amount.
        expect(find.byType(KindChip), findsNothing);
        expect(
          find.text(ScreenCopy.paymentToOwnAddress, skipOffstage: false),
          own ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Transparent · Post-quantum', skipOffstage: false),
          own ? findsNothing : findsOneWidget,
        );
        // Either card carries the transparent sign and its warning ink.
        final card = tester.widget<PayeeCard>(
          find.byType(PayeeCard, skipOffstage: false),
        );
        expect(card.transparent, isTrue);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-review',
          viewport: viewport,
          devicePixelRatio: 3,
          primaryControls: [approval],
          evidence: const {'productWidgets': true, 'region': 'first screen'},
        );

        await openDetails(tester);
        expect(detailBadges(tester), [ReviewInputAddressKind.postQuantum]);
        await Scrollable.ensureVisible(
          tester.element(
            find.descendant(
              of: find.byType(PaymentDetailsScreen),
              matching: find.byType(ReviewInputAddressBadge),
            ),
          ),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-details',
          viewport: viewport,
          devicePixelRatio: 3,
          primaryControls: const ['Back to review'],
          evidence: const {'productWidgets': true, 'region': 'outputs'},
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('details badges every post-quantum output and nothing else', (
    tester,
  ) async {
    await pumpReview(tester, GlobalKey(), 'post-quantum', viewports.first);
    await openDetails(tester);
    expect(detailBadges(tester), [
      ReviewInputAddressKind.postQuantum,
      ReviewInputAddressKind.postQuantum,
    ]);
    expect(tester.takeException(), isNull);
  });
}
