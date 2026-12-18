import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final view in captureViewports) {
    for (final voting in [false, true]) {
      testWidgets(
        'local context on ${voting ? 'voting' : 'payment'} ${view.name}',
        (tester) async {
          configureCaptureViewport(tester, view, safeArea: true);
          final service = RecordingSharedSpendService(canonicalRound: true);
          addTearDown(service.dispose);
          final source = service.votingRoundReview('ab' * 32);
          final round = NativeSigningRoundReview.fromNative(
            source,
            expectedBinding: source['review_binding'] as String,
          );
          final spend = spendReviewFixture('ordinary');
          for (final hidden in [false, true]) {
            final alias = AccountDisplayName.fromLocalInput(
              hidden ? 'Daily spending' : 'Hidden vault',
            );
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(view.brightness),
                home: Scaffold(
                  body: SafeArea(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: VaultIdentityScope(
                        name: hidden ? 'Calm Owl' : (alias).customLabel!,
                        shortId: null,
                        child: SigningIntentReview(
                          amountZat: voting
                              ? round.voting!.delegatedAmountZat
                              : spend.externalPaymentZat,
                          action: voting
                              ? ScreenCopy.youDelegate
                              : ScreenCopy.youSend,
                          accountName: alias,
                          isPassphraseWallet: hidden,
                          roundReview: voting ? round : null,
                          review: voting ? null : spend,
                          memberAmounts: syntheticMemberAmounts(
                            voting ? null : spend,
                          ),
                          detailsContent: const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            final from = tester.widget<Text>(
              find.byKey(const ValueKey('intent-from-alias')),
            );
            expect(
              from.textSpan!.toPlainText(),
              hidden ? 'From Calm Owl' : 'From Hidden vault',
            );
            expect(find.text('Hidden vault'), findsNothing);
            if (hidden) {
              expect(
                find.textContaining('Daily spending', findRichText: true),
                findsNothing,
              );
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
    }
  }
}
