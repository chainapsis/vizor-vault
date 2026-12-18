import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';

import 'support/design_capture.dart';
import 'support/payment_round_test_fixtures.dart';
import 'support/product_review_harness.dart';

Map<String, dynamic> _source(String scenario) => switch (scenario) {
  'ordinary' => productSpendRound('ordinary'),
  'one-time' => currentPaymentRound('mixed.json'),
  'transparent' => currentPaymentRound('owned-transparent.json'),
  'plain-transparent' => currentPaymentRound('plain-t-mainnet.json'),
  'self' => currentPaymentRound('owned-external.json'),
  _ => syntheticHistoricalPaymentRound(
    'output-roles/orchard-to-ironwood-mainnet.native-review.json',
  ),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts();
  });
  setUp(() {
    debugDefaultTargetPlatformOverride = iosCaptureFontPath.isEmpty
        ? TargetPlatform.android
        : TargetPlatform.iOS;
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);
  for (final (scenario, width, height, scale, brightness) in [
    for (final theme in Brightness.values)
      for (final (width, height, scale) in [
        (393.0, 852.0, 1.0),
        (320.0, 740.0, 2.0),
      ])
        for (final scenario in ['ordinary', 'one-time', 'move'])
          (scenario, width, height, scale, theme),
    ('one-time', 320.0, 568.0, 2.0, Brightness.dark),
    for (final scenario in ['transparent', 'plain-transparent', 'self'])
      (scenario, 375.0, 812.0, 1.0, Brightness.light),
  ]) {
    final viewport = (
      name:
          '${width.toInt()}-${height.toInt()}-${(scale * 100).round()}-${brightness.name}',
      size: Size(width, height),
      textScale: scale,
      brightness: brightness,
    );
    testWidgets('product details $scenario ${viewport.name}', (tester) async {
      final boundary = GlobalKey();
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final (:round, controller: _, :service) = await pumpProductReview(
        tester,
        _source(scenario),
        brightness: brightness,
        boundary: boundary,
      );
      final review = round.members.single.review.review;
      final approval = tester
          .widget<SlideToApprove>(find.byType(SlideToApprove))
          .label;
      Future<void> shot(String state, List<String> controls) =>
          captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-product-$state',
            viewport: viewport,
            devicePixelRatio: 3,
            primaryControls: controls,
            evidence: {'renderPath': 'SharedRequestScreen', 'region': state},
          );
      await shot('review', [approval]);
      await openProductReviewDetails(tester);
      final details = find.byType(PaymentDetailsScreen);
      expect(details, findsOneWidget);
      await shot('details', const ['Back to review']);
      Finder inDetails(Finder matching) =>
          find.descendant(of: details, matching: matching, skipOffstage: false);
      // Inputs: one row per funded pool, and a badge for one-time sources.
      for (final pool in review.poolBalances.where((p) => p.inputZat != 0)) {
        expect(
          inDetails(
            find.text(
              review.network.amount(pool.inputZat),
              skipOffstage: false,
            ),
          ),
          findsWidgets,
        );
      }
      final kinds = tester
          .widgetList<ReviewInputAddressBadge>(
            inDetails(
              find.byType(ReviewInputAddressBadge, skipOffstage: false),
            ),
          )
          .map((badge) => badge.kind);
      expect(
        kinds.contains(ReviewInputAddressKind.oneTime),
        scenario == 'one-time',
      );
      // Outputs: every valued output keeps its full address and amount.
      for (final output in review.outputs.where((o) => o.amountZat > 0)) {
        expect(
          inDetails(
            find.byWidgetPredicate(
              (w) => w is AddressBlock && w.address == output.address,
              skipOffstage: false,
            ),
          ),
          findsWidgets,
        );
        expect(
          inDetails(
            find.text(
              review.network.amount(output.amountZat),
              skipOffstage: false,
            ),
          ),
          findsWidgets,
        );
      }
      final outputs = inDetails(
        find.text(ScreenCopy.outputs, skipOffstage: false),
      );
      await Scrollable.ensureVisible(tester.element(outputs), alignment: .05);
      await tester.pumpAndSettle();
      await shot('outputs', const ['Back to review']);
      await tester.tap(find.text('Back to review'));
      await tester.pumpAndSettle();
      expect(details, findsNothing);
      expect(
        tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
        approval,
      );
      expect(service.approvals, isEmpty);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
