import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_signing_round_review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/passphrase_wallet_badge.dart';
import 'package:vault/ui/signing_intent_review.dart';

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
              hidden ? 'Daily spending' : 'Passphrase wallet',
            );
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(view.brightness),
                home: Scaffold(
                  body: SafeArea(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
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
                        detailsContent: const SizedBox.shrink(),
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
              hidden ? 'From Account 0' : 'From Passphrase wallet',
            );
            expect(
              find.byType(PassphraseWalletBadge),
              hidden ? findsOneWidget : findsNothing,
            );
            if (hidden) {
              expect(
                find.textContaining('Daily spending', findRichText: true),
                findsNothing,
              );
              final badge = tester.getRect(find.byType(PassphraseWalletBadge));
              final review = tester.getRect(find.byType(SigningIntentReview));
              expect(badge.left, greaterThanOrEqualTo(review.left));
              expect(badge.right, lessThanOrEqualTo(review.right));
              expect(badge.height, greaterThanOrEqualTo(24));
              final badgeText = find.descendant(
                of: find.byType(PassphraseWalletBadge),
                matching: find.text('Passphrase wallet'),
              );
              expect(
                tester.getSize(badgeText).height,
                closeTo(16 * view.textScale, .01),
                reason: 'The full scaled badge label stays on one line',
              );
              final textBounds = tester.getRect(badgeText);
              expect(textBounds.left, greaterThanOrEqualTo(badge.left));
              expect(textBounds.right, lessThanOrEqualTo(badge.right));
              if (view.textScale == 2) {
                expect(
                  badge.left,
                  tester
                      .getRect(
                        find.byKey(const ValueKey('verified-value-source')),
                      )
                      .left,
                  reason: 'The badge uses the full source width, including the mark column',
                );
                expect(
                  badge.top,
                  greaterThanOrEqualTo(
                    tester
                        .getRect(
                          find.byKey(const ValueKey('intent-from-alias')),
                        )
                        .bottom,
                  ),
                  reason: 'The source moves the entire badge to its next line',
                );
              } else {
                final aliasBounds = tester.getRect(
                  find.byKey(const ValueKey('intent-from-alias')),
                );
                if (badge.top >= aliasBounds.bottom) {
                  expect(
                    badge.left,
                    greaterThanOrEqualTo(
                      tester
                          .getRect(
                            find.byKey(const ValueKey('verified-value-source')),
                          )
                          .left,
                    ),
                  );
                  expect(
                    badge.right,
                    lessThanOrEqualTo(
                      tester
                          .getRect(
                            find.byKey(const ValueKey('verified-value-source')),
                          )
                          .right,
                    ),
                  );
                } else {
                  expect(badge.center.dy, closeTo(aliasBounds.center.dy, .01));
                  expect(badge.left, greaterThanOrEqualTo(aliasBounds.right));
                }
              }
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
    }
  }
}
