import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/independent_batch_review_body.dart';
import 'package:vault/ui/review_route.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/independent_batch_fakes.dart';

void main() {
  for (final (size, scale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(390, 844), 1.0, Brightness.dark),
    (const Size(320, 740), 2.0, Brightness.light),
  ]) {
    testWidgets(
      'shows batch totals once and all full addresses at $size/$scale/$brightness',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final semantics = tester.ensureSemantics();
        try {
          final envelope = independentBatchReview();
          final review = IndependentBatchReview.fromSharedNative(
            handle: envelope['handle'] as String,
            batchDigest: envelope['batchDigest'] as String,
            reviewHash: envelope['reviewHash'] as String,
            review: envelope['review'],
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(scale),
                  padding: const EdgeInsets.fromLTRB(0, 47, 0, 34),
                ),
                child: Scaffold(
                  body: SafeArea(
                    child: SingleChildScrollView(
                      child: IndependentBatchReviewBody(
                        review: review,
                        detailsSemanticsIdentifier:
                            VaultSemanticIds.reviewTransactionDetails,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          expect(tester.takeException(), isNull);
          expect(find.text('3 transactions'), findsOneWidget);
          expect(find.text('Network fee'), findsOneWidget);
          expect(find.text('Total leaving Account\u00a00'), findsOneWidget);
          final headline = find.byType(ReviewActionAmount);
          expect(headline, findsOneWidget);
          expect(
            tester.widget<ReviewActionAmount>(headline).amountZat,
            review.totalRecipientZat,
          );
          expect(
            tester
                .getSemantics(
                  find.byKey(const ValueKey('review-action-amount')),
                )
                .label,
            contains(formatZat(review.totalRecipientZat)),
          );
          expect(
            find.byWidgetPredicate(
              (widget) =>
                  widget is HazeAmountText &&
                  widget.amount == review.totalFeeZat,
            ),
            findsOneWidget,
          );
          for (final (index, item) in review.items.indexed) {
            expect(
              find.descendant(
                of: find.byKey(ValueKey('independent-batch-recipient-$index')),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is HazeChunkedValue &&
                      widget.value == item.external['address'],
                ),
              ),
              findsOneWidget,
            );
          }
          expect(
            find.textContaining('Seal'),
            findsNWidgets(review.items.length),
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
