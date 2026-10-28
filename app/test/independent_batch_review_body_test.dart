import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/independent_batch_review_body.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/independent_batch_fakes.dart';

void main() {
  testWidgets('shows batch totals once and every full recipient address', (
    tester,
  ) async {
    final envelope = independentBatchReview();
    final review = IndependentBatchReview.fromSharedNative(
      handle: envelope['handle'] as String,
      batchDigest: envelope['batchDigest'] as String,
      reviewHash: envelope['reviewHash'] as String,
      review: envelope['review'],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: IndependentBatchReviewBody(
              review: review,
              detailsSemanticsIdentifier:
                  VaultSemanticIds.reviewTransactionDetails,
            ),
          ),
        ),
      ),
    );

    expect(find.text('3 transactions'), findsOneWidget);
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Total leaving Account\u00a00'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is HazeAmountText &&
            widget.amount == review.totalRecipientZat,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is HazeAmountText && widget.amount == review.totalFeeZat,
      ),
      findsOneWidget,
    );
    for (final item in review.items) {
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is HazeChunkedValue &&
              widget.value == item.external['address'],
        ),
        findsOneWidget,
      );
    }
    expect(find.textContaining('Seal'), findsNWidgets(review.items.length));
  });
}
