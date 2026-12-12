import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/spend_review_fixtures.dart';

void main() {
  testWidgets(
    'camera payment checks the pushed facts page then returns to review',
    (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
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
            builder: (context, child) => VaultIdentityScope(
              name: 'Camera fixture vault',
              shortId: 'AB CD',
              child: child!,
            ),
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
        List<String> detailLabels() {
          final identity = find.byWidgetPredicate(
            (widget) => widget is DetailRow && widget.label == 'Signing with',
          );
          final labels = <String>[];
          tester.getSemantics(identity).parent!.visitChildren((node) {
            if (node.label.isNotEmpty) labels.add(node.label);
            return true;
          });
          return labels;
        }

        const headings = ['Pools', 'Inputs', 'Outputs', 'Expiry'];
        final entirePage = detailLabels();
        for (final heading in headings) {
          expect(entirePage.where((label) => label == heading), hasLength(1));
        }
        expect(
          headings.map(entirePage.indexOf),
          orderedEquals(headings.map(entirePage.indexOf).toList()..sort()),
        );
        void expectInSection(String? section, String label) {
          // Offscreen labels stay in this non-lazy details tree across scrolls.
          // Android can retain section context without demanding a visible header.
          expect(detailLabels(), entirePage);
          final start = section == null ? 0 : entirePage.indexOf(section) + 1;
          final next = section == null ? 0 : headings.indexOf(section) + 1;
          final end = next == headings.length
              ? entirePage.length
              : entirePage.indexOf(headings[next]);
          expect(
            entirePage.sublist(start, end).where((value) => value == label),
            hasLength(1),
          );
          expect(
            entirePage.where(
              (value) => value.split('\n').first == label.split('\n').first,
            ),
            hasLength(1),
          );
        }

        Future<void> expectRow(
          String? section,
          String role,
          String value, [
          String? address,
        ]) async {
          final row = find.byWidgetPredicate(
            (widget) => widget is DetailRow && widget.label == role,
          );
          await tester.ensureVisible(row);
          final node = tester.getSemantics(row);
          expect(
            node.label,
            [
              role,
              value,
              if (address != null) ScreenCopy.fullAddress(address),
            ].join('\n'),
          );
          // Android receives this entire merged row, not independent facts.
          expect(node.childrenCount, 0);
          expectInSection(section, node.label);
        }

        await expectRow(
          null,
          'Signing with',
          'Camera fixture vault\nVault ID A B C D',
        );
        await expectRow(null, 'Network', 'Zcash testnet');
        await tester.ensureVisible(find.byType(ReviewPoolFlow));
        final poolNodes = find.bySemanticsLabel('Ironwood');
        expect(poolNodes, findsNWidgets(2));
        final from = tester.getSemantics(poolNodes.at(0));
        final arrow = tester.getSemantics(find.bySemanticsLabel('To'));
        final to = tester.getSemantics(poolNodes.at(1));
        // Direction is positional: the two labels are distinct siblings around
        // the arrow, on the same visual line, even at phone width.
        expect(from.parent, same(arrow.parent));
        expect(to.parent, same(arrow.parent));
        final siblings = <int>[];
        from.parent!.visitChildren((node) {
          siblings.add(node.id);
          return true;
        });
        expectInSection('Pools', 'To');
        final poolStart = entirePage.indexOf('Pools');
        final poolEnd = entirePage.indexOf('Inputs');
        expect(
          entirePage.sublist(poolStart + 1, poolEnd),
          containsAllInOrder(['Ironwood', 'To', 'Ironwood']),
        );
        final index = siblings.indexOf(arrow.id);
        expect(siblings.sublist(index - 1, index + 2), [
          from.id,
          arrow.id,
          to.id,
        ]);
        final fromRect = tester.getRect(poolNodes.at(0));
        final arrowRect = tester.getRect(find.bySemanticsLabel('To'));
        final toRect = tester.getRect(poolNodes.at(1));
        expect(fromRect.right, lessThanOrEqualTo(arrowRect.left));
        expect(arrowRect.right, lessThanOrEqualTo(toRect.left));
        expect(
          fromRect.overlaps(
            Rect.fromLTRB(
              fromRect.left,
              arrowRect.top,
              toRect.right,
              arrowRect.bottom,
            ),
          ),
          isTrue,
        );
        expect(
          toRect.overlaps(
            Rect.fromLTRB(
              fromRect.left,
              arrowRect.top,
              toRect.right,
              arrowRect.bottom,
            ),
          ),
          isTrue,
        );
        await expectRow('Inputs', '1 note · Ironwood', formatZat(1000000));
        await expectRow(
          'Outputs',
          'To ${compactReviewAddress(recipient.address)}',
          formatZat(recipient.amountZat),
          recipient.address,
        );
        await expectRow(
          'Outputs',
          'Change',
          formatZat(change.amountZat),
          change.address,
        );
        await expectRow('Outputs', 'Fee', formatZat(review.feeZat));
        await expectRow(
          'Expiry',
          'Expires at block',
          formatBlockHeight(review.expiryHeight),
        );
        final back = find.text('Back to review');
        await tester.ensureVisible(back);
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsNothing);
        expect(find.text('Review payment'), findsOneWidget);
      } finally {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        semantics.dispose();
      }
    },
  );
}
