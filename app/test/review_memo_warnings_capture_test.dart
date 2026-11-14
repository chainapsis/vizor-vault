import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/spend_review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/disclosure_row.dart';
import 'package:vault/ui/review_presentation.dart';
import 'package:vault/ui/scroll_affordance.dart';
import 'package:vault/ui/signing_intent_review.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/vault_components.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

const _enabled = bool.fromEnvironment('REVIEW_MEMO_CAPTURE');
const _baseline = bool.fromEnvironment('REVIEW_MEMO_BASELINE');
const _memo =
    'Invoice 2026-11-042 for consulting services rendered in October. '
    'Payment reference KX-88213. Please keep this memo for your records. '
    'Thank you for your business and prompt payment. Questions about this '
    'invoice can be sent to the billing desk. Late fees may apply after '
    'thirty days. This transfer settles the full outstanding balance on the '
    'account as agreed in our last call.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    for (final scenario in [
      'short',
      'long-high-fee',
      'warnings',
      'recipients',
    ]) {
      testWidgets('review memo $scenario ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final fields = spendReviewFields(
          scenario == 'recipients' ? 'many-recipients' : 'empty-memo',
        );
        final outputs = (fields['outputs'] as List)
            .cast<Map<String, dynamic>>();
        if (scenario == 'recipients') {
          // Four-recipient profile maximum, public presentation facts only.
          final retained = outputs.last;
          outputs.removeRange(4, outputs.length - 1);
          retained['action_index'] = 4;
          retained['amount_zat'] = 950000;
          fields['external_payment_zat'] = 40000;
          fields['external_debit_zat'] = 50000;
          fields['outputs'] = outputs;
          final pool = (fields['pool_balances'] as List)
              .cast<Map<String, dynamic>>()
              .singleWhere((p) => p['pool'] == 'ironwood');
          pool['output_zat'] = 990000;
          // Keep the original eight-action padding facts in the presentation model.
        }
        if (scenario == 'long-high-fee' || scenario == 'recipients') {
          for (final output in outputs.where(
            (o) => o['role'] == 'external_payment',
          )) {
            final bytes = utf8.encode(_memo);
            output['memo'] = [...bytes, ...List.filled(512 - bytes.length, 0)];
            output['memo_kind'] = 'text';
          }
        }
        if (scenario == 'long-high-fee') {
          const fee = 700000;
          fields['fee_zat'] = fee;
          fields['fee_above_standard'] = true;
          fields['fee_overpay_zat'] = fee - 10000;
          fields['external_debit_zat'] = 900000;
          outputs.last['amount_zat'] = 100000;
          final pool = (fields['pool_balances'] as List)
              .cast<Map<String, dynamic>>()
              .singleWhere((p) => p['pool'] == 'ironwood');
          pool['output_zat'] = 300000;
          pool['net_zat'] = fee;
        }
        if (scenario == 'warnings') {
          fields['expiry_height'] = 0;
          fields['change_index_unusual'] = true;
        }
        final review = SpendReview.fromVerifiedFacts(fields);
        final boundary = GlobalKey();
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final approval = ScreenCopy.slideTo(
          ScreenCopy.sendAmountVerb(
            formatReviewZecAmount(review.externalPaymentZat),
          ),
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
                  body: ScrollAffordance(
                    controller: scroll,
                    builder: (controller) => SingleChildScrollView(
                      controller: controller,
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                      child: SigningIntentReview(
                        review: review,
                        amountZat: review.externalPaymentZat,
                        action: ScreenCopy.youSend,
                        accountName: AccountDisplayName.defaultAccount0,
                        detailsIncludeAccount: false,
                        detailsContent: SpendReviewBody(review: review),
                      ),
                    ),
                  ),
                  bottomNavigationBar: ReviewApprovalDock(
                    binding: 'public-presentation-fixture',
                    label: approval,
                    showCancel: false,
                    onCompleted: () {},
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
          scenario: '$scenario-$state',
          viewport: viewport,
          primaryControls: [approval],
          evidence: {
            'productWidget': 'SigningIntentReview',
            'publicPresentationOnly': true,
            'nativeAdmissionClaimed': false,
            'recipientCount': review.payments.length,
            'feeZat': review.feeZat,
            'expiryHeight': review.expiryHeight,
            'feeAboveStandard': review.feeAboveStandard,
            'changeIndexUnusual': review.changeIndexUnusual,
            'feeTop': tester.getTopLeft(find.text(ScreenCopy.networkFee)).dy,
            'totalTop': tester.getTopLeft(find.text(ScreenCopy.intentTotal)).dy,
          },
        );
        await shot('top');
        if (scenario == 'long-high-fee') {
          if (!_baseline) {
            await tester.ensureVisible(find.byType(VaultDisclosureRow).first);
            await tester.tap(find.byType(VaultDisclosureRow).first);
            await tester.pumpAndSettle();
          }
          await shot('open');
        }
        if (scenario == 'warnings' || scenario == 'recipients') {
          await tester.drag(
            find.byType(SingleChildScrollView).first,
            const Offset(0, -2000),
          );
          await tester.pumpAndSettle();
          await shot('end');
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !_enabled);
    }
  }
}
