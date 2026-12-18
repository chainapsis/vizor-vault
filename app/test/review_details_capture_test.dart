import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/payment_round_test_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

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
        for (final scenario in ['ordinary', 'one-time'])
          (scenario, width, height, scale, theme),
    ('ordinary', 375.0, 812.0, 1.0, Brightness.light),
    ('one-time', 375.0, 812.0, 1.0, Brightness.dark),
    ('one-time', 320.0, 568.0, 2.0, Brightness.dark),
    ('transparent', 375.0, 812.0, 1.0, Brightness.light),
  ]) {
    final viewport = (
      name:
          '${width.toInt()}-${height.toInt()}-${(scale * 100).round()}-${brightness.name}',
      size: Size(width, height),
      textScale: scale,
      brightness: brightness,
    );
    testWidgets('product details $scenario ${viewport.name}', (tester) async {
      NativeSigningRoundReview? round;
      if (scenario != 'ordinary') {
        final raw = currentPaymentRound(
          scenario == 'one-time' ? 'mixed.json' : 'owned-transparent.json',
        );
        round = NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: raw['review_binding'] as String,
        );
      }
      final review =
          round?.members.single.review.review ?? spendReviewFixture('ordinary');
      final approval = ScreenCopy.slideTo(
        ScreenCopy.sendAmountVerb(
          formatReviewZecAmount(review.externalPaymentZat),
        ),
      );
      final boundary = GlobalKey();
      var approvals = 0;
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
            theme: buildAppTheme(brightness),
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
                      roundReview: round,
                      review: round == null ? review : null,
                      memberAmounts: syntheticMemberAmounts(
                        round == null ? review : null,
                      ),
                      detailsIncludeAccount: false,
                      detailsContent: round == null
                          ? SpendReviewBody(
                              review: review,
                              retainedZat: syntheticRetainedZat(review),
                              showSigningAccount: false,
                              detailsSemanticsIdentifier:
                                  VaultSemanticIds.reviewTransactionDetails,
                            )
                          : SigningRoundReviewBody(
                              review: round,
                              showSigningAccount: false,
                              detailsSemanticsIdentifier:
                                  VaultSemanticIds.reviewTransactionDetails,
                            ),
                    ),
                  ),
                ),
                bottomNavigationBar: ReviewApprovalDock(
                  binding: 'public-presentation-only',
                  label: approval,
                  onCompleted: () => approvals++,
                  onCancel: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> shot(String state) => captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: '$scenario-product-$state',
        viewport: viewport,
        devicePixelRatio: 3,
        primaryControls: [state == 'review' ? approval : 'Close'],
        evidence: {
          'productWidgets': true,
          'proposalImported': false,
          'region': state,
          'hostType': iosCaptureFontPath.isEmpty
              ? 'Android Roboto'
              : 'macOS SF Pro',
          'feeZat': review.feeZat,
          'externalDebitZat': review.externalDebitZat,
          'inputAmounts': [for (final i in review.inputs) i.valueZat],
          'transparentInputAmounts': [
            for (final i in review.transparentInputs) i.valueZat,
          ],
          'outputAmounts': [for (final o in review.outputs) o.amountZat],
          'inputSources': [for (final i in review.inputs) i.addressSource.name],
          'poolNets': [for (final p in review.poolBalances) p.netZat],
          'expiryHeight': review.expiryHeight,
          'offlineWarning': ScreenCopy.offlineChainLimit,
          'approvalLabelBehindSheet': approval,
        },
      );
      if (scenario != 'transparent') {
        expect(
          find.text('${ScreenCopy.inputs} · ${ScreenCopy.oneTimeAddress}'),
          scenario == 'one-time' ? findsOneWidget : findsNothing,
        );
        final summaryRows = tester.widgetList<IntentSummaryRow>(
          find.byType(IntentSummaryRow),
        );
        expect(
          summaryRows
              .singleWhere((row) => row.label == ScreenCopy.networkFee)
              .amountZat,
          review.feeZat,
        );
        expect(
          summaryRows
              .singleWhere((row) => row.label == ScreenCopy.intentTotal)
              .amountZat,
          review.externalDebitZat,
        );
        await shot('review');
      }
      final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
      await Scrollable.ensureVisible(tester.element(details));
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.text('Request digest'), findsNothing);
      if (scenario != 'transparent') await shot('overview');
      await Scrollable.ensureVisible(
        tester.element(
          scale > 1
              ? find.byKey(const ValueKey('review-input-1'))
              : find.descendant(
                  of: find.byKey(const ValueKey('review-inputs')),
                  matching: find.text(ScreenCopy.inputs),
                ),
        ),
        alignment: 0.08,
      );
      await tester.pumpAndSettle();
      final kinds = tester
          .widgetList<ReviewInputAddressBadge>(
            find.descendant(
              of: find.byKey(const ValueKey('review-inputs')),
              matching: find.byType(ReviewInputAddressBadge),
            ),
          )
          .map((w) => w.kind)
          .toList();
      expect(
        kinds,
        scenario == 'one-time'
            ? [
                ReviewInputAddressKind.oneTime,
                ReviewInputAddressKind.oneTime,
                ReviewInputAddressKind.shielded,
              ]
            : scenario == 'transparent'
            ? [ReviewInputAddressKind.transparent]
            : [ReviewInputAddressKind.shielded],
      );
      expect(find.text('Refund address'), findsNothing);
      if (scenario == 'transparent') {
        expect(review.transparentInputs.single.valueZat, 85000);
        expect(review.inputs, isEmpty);
      }
      await shot('inputs');
      if (scenario != 'transparent') {
        final outputs = find.byKey(const ValueKey('single-send-outputs'));
        await Scrollable.ensureVisible(
          tester.element(outputs),
          alignment: 0.05,
        );
        await tester.pumpAndSettle();
        await shot('outputs');
        final technical = find.byKey(
          const ValueKey('review-technical-details'),
        );
        await Scrollable.ensureVisible(tester.element(technical));
        await tester.tap(technical);
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(
          tester.element(find.text(ScreenCopy.requestDigest)),
          alignment: 0.05,
        );
        await tester.pumpAndSettle();
        await shot('technical');
      }
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(approvals, 0);
      expect(
        tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
        approval,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
