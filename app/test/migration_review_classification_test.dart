import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/spend_review_fixtures.dart';

void main() {
  test('local move classification includes zero-valued native padding', () {
    final review = spendReviewFixture('pool-movement');
    expect(review.scope, isA<SingleSpendScope>());
    expect(
      review.inputs.where(
        (input) =>
            input.authorization == SpendInputAuthorization.preauthorizedDummy,
      ),
      isNotEmpty,
    );
    expect(review.orchardToIronwoodOutput, same(review.outputs.single));
    expect(review.orchardToIronwoodOutput!.amountZat, 990000);
    expect(review.externalPaymentZat, 0);
    expect(review.externalDebitZat, review.feeZat);
  });

  for (final scenario in [
    'ordinary',
    'self',
    'max-no-change',
    'multiple-change',
    'mixed-pools',
    'dependent',
    'migration-mixed-inputs',
    'migration-multiple-outputs',
    'migration-external',
    'migration-owned-external',
    'migration-orchard-output',
    'migration-ironwood-input',
    'migration-zero-required',
  ]) {
    test('valid adjacent $scenario retains generic review', () {
      // Recompute each scenario's balances, actions and signature locations;
      // rejection by the parser would not exercise the derived classification.
      final review = spendReviewFixture(scenario);
      expect(review.orchardToIronwoodOutput, isNull);
    });
  }

  test(
    'the classification proves effects rather than a host operation name',
    () {
      final ordinarySelfMove = spendReviewFields('pool-movement');
      expect(ordinarySelfMove.containsKey('intent'), isFalse);
      expect(ordinarySelfMove.containsKey('wallet_balance'), isFalse);
      final review = SpendReview.fromVerifiedFacts(ordinarySelfMove);
      expect(review.orchardToIronwoodOutput!.amountZat, 990000);
      expect(review.inputs.where((input) => input.valueZat > 0), hasLength(1));
    },
  );
}
