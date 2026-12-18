import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final (size, scale) in [
      (const Size(393, 852), 1.0),
      (const Size(320, 740), 2.0),
    ]) {
      for (final scenario in [
        'vote',
        'shielding',
        'ironwood',
        'unlabelled-transparent',
        'unlabelled-multi',
      ]) {
        final view = (
          name:
              '${size.width.toInt()}-${size.height.toInt()}-${(scale * 100).toInt()}-${brightness.name}',
          size: size,
          textScale: scale,
          brightness: brightness,
        );
        testWidgets('$scenario keeps the verified effect ${view.name}', (
          tester,
        ) async {
          configureCaptureViewport(tester, view, safeArea: true);
          final service = RecordingSharedSpendService(canonicalRound: true);
          addTearDown(service.dispose);
          final source = switch (scenario) {
            'vote' => service.votingRoundReview('ab' * 32),
            'shielding' => shieldingRoundForDisplay(
              service.defaultRoundReview('ab' * 32),
            ),
            _ => null,
          };
          final round = source == null
              ? null
              : NativeSigningRoundReview.fromNative(
                  source,
                  expectedBinding: source['review_binding'] as String,
                );
          final spend = switch (scenario) {
            'ironwood' => spendReviewFixture('migration-orchard'),
            'unlabelled-transparent' => spendReviewFixture(
              'transparent-output',
            ),
            'unlabelled-multi' => spendReviewFixture('three-mixed-recipients'),
            _ => null,
          };
          final (title, action, amount) = switch (scenario) {
            'vote' => (
              ScreenCopy.delegateVotingPower,
              ScreenCopy.youDelegate,
              round!.voting!.delegatedAmountZat,
            ),
            'shielding' => (
              ScreenCopy.reviewShielding,
              ScreenCopy.youShield,
              round!.shieldedValueIncreaseZat,
            ),
            'ironwood' => (
              ScreenCopy.reviewMigration,
              ScreenCopy.youMove,
              spend!.orchardToIronwoodOutput!.amountZat,
            ),
            _ => (
              ScreenCopy.reviewPayment,
              ScreenCopy.youSend,
              spend!.externalPaymentZat,
            ),
          };
          final formatted = formatReviewZecAmount(amount);
          final label = ScreenCopy.slideTo(switch (scenario) {
            'vote' => ScreenCopy.delegateAmountVerb(formatted),
            'shielding' => ScreenCopy.protectAmountVerb(formatted),
            'ironwood' => ScreenCopy.moveAmountVerb(formatted),
            _ => ScreenCopy.sendAmountVerb(formatted),
          });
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
                    appBar: vaultAppBar(context, title: Text(title)),
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: VaultIdentityScope(
                        name: 'Vault 1',
                        shortId: null,
                        child: SigningIntentReview(
                          amountZat: amount,
                          action: action,
                          accountName: AccountDisplayName.defaultAccount0,
                          roundReview: round,
                          review: spend,
                          memberAmounts: syntheticMemberAmounts(spend),
                          detailsContent: round == null
                              ? SpendReviewBody(
                                  review: spend!,
                                  retainedZat: syntheticRetainedZat(spend),
                                )
                              : SigningRoundReviewBody(review: round),
                        ),
                      ),
                    ),
                    bottomNavigationBar: ReviewApprovalDock(
                      binding: 'public-effects-presentation',
                      label: label,
                      onCompleted: () => approvals++,
                      onCancel: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(title), findsOneWidget);
          expect(
            tester
                .widget<CurrentReviewActionAmount>(
                  find.byType(CurrentReviewActionAmount),
                )
                .amountZat,
            amount,
          );
          if (scenario == 'vote') {
            expect(find.text(ScreenCopy.noFundsSent), findsOneWidget);
            expect(find.text(round!.voting!.roundName), findsOneWidget);
            expect(
              find.text('${round.voting!.snapshotHeight}'),
              findsOneWidget,
            );
            expect(find.text(ScreenCopy.snapshotFromWallet), findsOneWidget);
            expect(find.text(ScreenCopy.networkFee), findsNothing);
          }
          if (scenario == 'shielding' || scenario == 'ironwood') {
            expect(find.text(ScreenCopy.move), findsOneWidget);
            expect(find.byType(KindChip), findsOneWidget);
            final fee = spend?.feeZat ?? round!.feeZat;
            expect(
              tester
                  .widget<IntentSummaryRow>(
                    find.widgetWithText(
                      IntentSummaryRow,
                      ScreenCopy.intentTotal,
                    ),
                  )
                  .amountZat,
              fee,
            );
          }
          if (scenario.startsWith('unlabelled-')) {
            expect(find.textContaining('Swap deposit'), findsNothing);
            expect(find.textContaining('gift card'), findsNothing);
            expect(find.text(ScreenCopy.noFundsSent), findsNothing);
            expect(
              find.textContaining(
                scenario == 'unlabelled-multi'
                    ? 'The address and amount for 1 recipient'
                    : 'The recipient’s address and amount',
              ),
              findsOneWidget,
            );
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-product-review',
            viewport: view,
            primaryControls: [label],
            evidence: {
              'reviewedZat': amount,
              'requestType': round?.purpose.name ?? 'public-payment-fixture',
              'nativeAdmission': false,
              if (scenario == 'vote')
                'snapshotHeight': round!.voting!.snapshotHeight,
            },
          );
          expect(approvals, 0);
        });
      }
    }
  }
}
