import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

import 'support/design_capture.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/independent_adapter_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts();
  });
  for (final brightness in Brightness.values) {
    for (final (size, scale) in [
      (const Size(393, 852), 1.0),
      (const Size(320, 740), 2.0),
    ]) {
      for (final ordered in [false, true]) {
        final scenario = ordered ? 'batch' : 'multi';
        final viewport = (
          name:
              '${size.width.toInt()}-${size.height.toInt()}-${(scale * 100).toInt()}-${brightness.name}',
          size: size,
          textScale: scale,
          brightness: brightness,
        );
        testWidgets('$scenario review and drill-down ${viewport.name}', (
          tester,
        ) async {
          debugDefaultTargetPlatformOverride = iosCaptureFontPath.isEmpty
              ? TargetPlatform.android
              : TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          configureCaptureViewport(tester, viewport, safeArea: true);
          final source = repeatIndependentRoundMembers(
            independentReviewCapture('ordinary-send-review.json'),
            count: 2,
          );
          final round = ordered
              ? NativeSigningRoundReview.fromNative(
                  source,
                  expectedBinding: source['review_binding'] as String,
                )
              : null;
          final spend = spendReviewFixture('three-mixed-recipients');
          final amount =
              round?.presentation.headlineZat ?? spend.externalPaymentZat;
          final approval = ScreenCopy.slideTo(
            ScreenCopy.sendAmountVerb(formatReviewZecAmount(amount)),
          );
          final boundary = GlobalKey();
          var approvals = 0;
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
                      title: Text(
                        ordered
                            ? ScreenCopy.reviewTransactions
                            : ScreenCopy.reviewPayment,
                      ),
                    ),
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: VaultIdentityScope(
                        name: 'Vault 1',
                        shortId: null,
                        child: SigningIntentReview(
                          amountZat: amount,
                          action: ScreenCopy.youSend,
                          review: ordered ? null : spend,
                          memberAmounts: syntheticMemberAmounts(
                            ordered ? null : spend,
                          ),
                          roundReview: round,
                          accountName: AccountDisplayName.defaultAccount0,
                          detailsContent: round == null
                              ? SpendReviewBody(
                                  review: spend,
                                  retainedZat: syntheticRetainedZat(spend),
                                )
                              : SigningRoundReviewBody(review: round),
                        ),
                      ),
                    ),
                    bottomNavigationBar: ReviewApprovalDock(
                      binding: 'synthetic-review-presentation',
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
          final dock = find.byType(ReviewApprovalDock);
          final firstDock = tester.getRect(dock);
          Future<void> capture(String view) => captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-product-$view',
            viewport: viewport,
            primaryControls: [approval],
            evidence: {
              'paymentZat': amount,
              'debitZat': round?.totalLeavingZat ?? spend.externalDebitZat,
              'memberOrdinals': round?.members.map((m) => m.ordinal).toList(),
              'nativeAdmission': false,
            },
          );
          await capture('review');
          final count = round?.members.length ?? spend.payments.length;
          for (var index = 0; index < count; index++) {
            final details = find.byKey(
              ValueKey(
                ordered
                    ? 'review-transaction-details-${round!.members[index].ordinal}'
                    : 'review-recipient-details-$index',
              ),
            );
            final disclosure = find.descendant(
              of: details,
              matching: find.text(
                ordered
                    ? ScreenCopy.transactionOf(index + 1, count)
                    : ScreenCopy.details,
              ),
            );
            await tester.ensureVisible(disclosure);
            await tester.tap(disclosure);
            await tester.pumpAndSettle();
            expect(tester.getRect(dock), firstDock);
            expect(approvals, 0);
            if (!ordered) {
              final output = spend.payments[index];
              final address = find.byKey(
                ValueKey('verified-value-output-address-$index'),
              );
              if (scale == 1) {
                await Scrollable.ensureVisible(
                  tester.element(
                    find.byKey(ValueKey('verified-recipient-card-$index')),
                  ),
                );
                await tester.pumpAndSettle();
              }
              expect(
                tester
                    .widget<VaultChunkedValue>(
                      find.descendant(
                        of: address,
                        matching: find.byType(VaultChunkedValue),
                      ),
                    )
                    .value,
                output.address,
              );
            } else {
              final outputs = tester
                  .widgetList<VaultChunkedValue>(
                    find.descendant(
                      of: details,
                      matching: find.byType(VaultChunkedValue),
                    ),
                  )
                  .map((value) => value.value);
              expect(
                outputs,
                round!.members[index].review.review.outputs.map(
                  (output) => output.address,
                ),
              );
            }
            await capture('detail-${index + 1}');
            await tester.ensureVisible(disclosure);
            await tester.tap(disclosure);
            await tester.pumpAndSettle();
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
