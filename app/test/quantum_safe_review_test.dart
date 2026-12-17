import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

/// Payments from Ironwood to Quantum-Safe addresses: the own-address marker on
/// the first screen of the review, and the Quantum-Safe type in details, where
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
    SpendReview review,
    CaptureViewport viewport,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final approval = ScreenCopy.slideTo(
      ScreenCopy.sendAmountVerb(
        formatReviewZecAmount(review.externalPaymentZat),
      ),
    );
    configureCaptureViewport(
      tester,
      viewport,
      safeArea: true,
      devicePixelRatio: 3,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(viewport.brightness),
          home: Builder(
            builder: (context) => Scaffold(
              appBar: vaultAppBar(
                context,
                title: const Text(ScreenCopy.reviewPayment),
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: VaultIdentityScope(
                  name: 'Vault 1',
                  shortId: null,
                  child: SigningIntentReview(
                    amountZat: review.externalPaymentZat,
                    action: ScreenCopy.youSend,
                    accountName: AccountDisplayName.defaultAccount0,
                    review: review,
                    detailsIncludeAccount: false,
                    // The product discards this widget and opens its own page.
                    detailsContent: const SizedBox.shrink(),
                    onOpenDetails: (_) => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (page) => PaymentDetailsScreen(
                          review: review,
                          account: 'Vault 1',
                          onBack: () => Navigator.of(page).pop(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              bottomNavigationBar: ReviewApprovalDock(
                binding: 'public-presentation-only',
                label: approval,
                onCompleted: () {},
                onCancel: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return approval;
  }

  Future<void> openDetails(WidgetTester tester) async {
    final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
    await Scrollable.ensureVisible(tester.element(details));
    await tester.pumpAndSettle();
    await tester.tap(details);
    await tester.pumpAndSettle();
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
    for (final scenario in ['quantum-safe-own', 'quantum-safe-external']) {
      final own = scenario == 'quantum-safe-own';
      testWidgets('$scenario review and details at ${viewport.name}', (
        tester,
      ) async {
        final boundary = GlobalKey();
        final review = spendReviewFixture(scenario);
        expect(review.payments.single.role, switch (own) {
          true => SpendOutputRole.claimedOwnPayment,
          false => SpendOutputRole.externalPayment,
        });
        final approval = await pumpReview(tester, boundary, review, viewport);

        // Own and external reviews differ before any scrolling: the own one
        // carries a marker above the amount, and its card names the address
        // as ours where the external one names its type.
        final marker = find.descendant(
          of: find.byType(KindChip),
          matching: find.text(ScreenCopy.paymentToOwnAddress),
        );
        expect(marker, own ? findsOneWidget : findsNothing);
        expect(
          find.text(ScreenCopy.paymentToOwnAddress),
          own ? findsNWidgets(2) : findsNothing,
        );
        expect(
          find.text(ScreenCopy.quantumSafeAddress),
          own ? findsNothing : findsOneWidget,
        );
        if (own) {
          final top = tester.getRect(find.byType(AppBar)).bottom;
          final bottom = tester.getRect(find.byType(ReviewApprovalDock)).top;
          final shown = tester.getRect(marker);
          expect(shown.top, greaterThanOrEqualTo(top));
          expect(shown.bottom, lessThanOrEqualTo(bottom));
        }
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
        expect(detailBadges(tester), [ReviewInputAddressKind.quantumSafe]);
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

  testWidgets('details badges every Quantum-Safe output and nothing else', (
    tester,
  ) async {
    final review = spendReviewFixture('quantum-safe');
    await pumpReview(tester, GlobalKey(), review, viewports.first);
    await openDetails(tester);
    expect(detailBadges(tester), [
      ReviewInputAddressKind.quantumSafe,
      ReviewInputAddressKind.quantumSafe,
    ]);
    expect(tester.takeException(), isNull);
  });
}
