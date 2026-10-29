import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/independent_batch_review_body.dart';
import 'package:vault/ui/review_route.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/ui/verified_value_flow.dart';
import 'package:vault/ui/copy/screen_copy.dart';

import 'support/independent_batch_fakes.dart';

void main() {
  testWidgets('arbitrary memo data remains reachable from its recipient card', (
    t,
  ) async {
    final envelope = independentBatchReview(count: 2);
    final fields = envelope['review'] as Map<String, dynamic>;
    final items = fields['items'] as List;
    final first = items.first as Map<String, dynamic>;
    final external =
        (first['review'] as Map<String, dynamic>)['external']
            as Map<String, dynamic>;
    external['memo_kind'] = 'arbitrary';
    external['memo'] = [0xf5, ...List<int>.filled(511, 0)];
    final review = IndependentBatchReview.fromSharedNative(
      handle: envelope['handle'] as String,
      batchDigest: envelope['batchDigest'] as String,
      reviewHash: envelope['reviewHash'] as String,
      review: fields,
    );
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: IndependentBatchReviewBody(review: review),
          ),
        ),
      ),
    );
    expect(find.text(ScreenCopy.memoDataDetails), findsOneWidget);
    await t.ensureVisible(find.text(ScreenCopy.transactionDetails));
    await t.tap(find.text(ScreenCopy.transactionDetails));
    await t.pumpAndSettle();
    expect(
      t.widget<ReviewMemoBytes>(find.byType(ReviewMemoBytes)).rawHex,
      review.items.first.memoHex,
    );
    expect(t.takeException(), isNull);
  });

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
