import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/spend_review_fixtures.dart';

void main() {
  testWidgets(
    'camera payment checks the pushed facts page then returns to review',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final review = spendReviewFixture('ordinary');
        final recipient = review.outputs.singleWhere(
          (output) => output.role == SpendOutputRole.externalPayment,
        );
        final change = review.outputs.singleWhere(
          (output) => output.role == SpendOutputRole.ownedInternal,
        );
        const memo = 'Seal G1 synthetic external memo';
        expect(recipient.memo!.decodedText, memo);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                appBar: AppBar(title: const Text('Review payment')),
                body: SingleChildScrollView(
                  child: SigningIntentReview(
                    amountZat: review.externalPaymentZat,
                    action: ScreenCopy.youSend,
                    accountName: AccountDisplayName.defaultAccount0,
                    review: review,
                    detailsContent: SpendReviewDetails(
                      review: review,
                      outputs: verifiedSpendOutputs(
                        review,
                        AccountDisplayName.defaultAccount0,
                      ),
                    ),
                    onOpenDetails: (_) => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (detailsContext) => PaymentDetailsScreen(
                          review: review,
                          account: 'Account 0',
                          onBack: () => Navigator.of(detailsContext).pop(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final memoNode = find.bySemanticsLabel(RegExp(RegExp.escape(memo)));
        await tester.ensureVisible(memoNode);
        expect(memoNode, findsOneWidget);
        final details = find.text('Transaction details');
        await tester.ensureVisible(details);
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsOneWidget);
        expect(find.text('Hashes and memo bytes'), findsNothing);
        for (final text in [
          'Zcash testnet',
          '1 note · Ironwood',
          formatZat(1000000),
          formatZat(recipient.amountZat),
          'Change',
          formatZat(change.amountZat),
          'Expires at block',
          formatBlockHeight(review.expiryHeight),
        ]) {
          final field = find.text(text).first;
          await tester.ensureVisible(field);
          expect(field.hitTestable(), findsOneWidget);
        }
        for (final address in [recipient.address, change.address]) {
          final block = find.byWidgetPredicate(
            (widget) => widget is AddressBlock && widget.address == address,
          );
          await tester.ensureVisible(block);
          expect(
            find.bySemanticsLabel(
              RegExp(RegExp.escape(ScreenCopy.fullAddress(address))),
            ),
            findsOneWidget,
          );
        }
        final back = find.text('Back to review');
        await tester.ensureVisible(back);
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsNothing);
        expect(find.text('Review payment'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );
}
