import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/review.dart';

import 'support/mixed_pool_fakes.dart';

void main() {
  test(
    'binds public core review to two owned pools and exact economic totals',
    () {
      final source = mixedPoolReviewFixture();
      final review = reviewedOperationFromNative(source) as MixedPoolReview;
      expect(review.orchardInputZat, 600000);
      expect(review.ironwoodInputZat, 400000);
      expect(review.selectedInputTotalZat, 1000000);
      expect(review.recipientZat, 200000);
      expect(review.feeZat, 20000);
      expect(review.totalDebitZat, 220000);
      expect(review.change['amount_zat'], 780000);
      expect(review.orchardValueBalanceZat, 600000);
      expect(review.ironwoodValueBalanceZat, -580000);
      (source['review'] as Map)['fee_zat'] = 1;
      expect(review.feeZat, 20000);
      expect(
        () => review.inputs.first['value_zat'] = 1,
        throwsUnsupportedError,
      );
      expect(() => review.change['amount_zat'] = 1, throwsUnsupportedError);
      expect(
        () => TransactionReview.fromNative(mixedPoolReviewFixture()),
        throwsFormatException,
      );
    },
  );

  test(
    'rejects envelope/profile substitution and malformed native bindings',
    () {
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (value) => value.remove('profile'),
        (value) => value['profile'] = 'ordinary_v1',
        (value) => value['profile'] = 'multiple_recipient_v1',
        (value) => value['profile'] = 'independent_transaction_batch_v1',
        (value) => value['extra'] = true,
        (value) => value['ok'] = 1,
        (value) => value['handle'] = 'B' * 64,
        (value) => value['reviewHash'] = 'x' * 64,
        (value) => value['requestDigest'] = 'a' * 63,
        (value) => value['effectHash'] = 'a' * 64,
      ]) {
        final source = mixedPoolReviewFixture();
        mutate(source);
        expect(() => MixedPoolReview.fromNative(source), throwsFormatException);
      }
    },
  );

  test(
    'rejects inconsistent pool ownership presentation, topology and balances',
    () {
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (fields) => fields['extra'] = true,
        (fields) => fields['network'] = 'mainnet',
        (fields) => fields['transaction_version'] = 6.0,
        (fields) => fields['consensus_branch_id'] = 0,
        (fields) => fields['orchard_action_count'] = 3,
        (fields) => fields['ironwood_action_count'] = 2.0,
        (fields) => fields['expiry_height'] = -1,
        (fields) => fields['fee_zat'] = 0,
        (fields) => fields['recipient_zat'] = 1,
        (fields) => fields['total_debit_zat'] = 1,
        (fields) => fields['orchard_value_balance_zat'] = 599999,
        (fields) => fields['ironwood_value_balance_zat'] = 580000,
        (fields) => fields['orchard_value_balance_zat'] = 600000.0,
        (fields) => (fields['inputs'] as List).removeLast(),
        (fields) =>
            ((fields['inputs'] as List).first as Map)['pool'] = 'sapling',
        (fields) =>
            ((fields['inputs'] as List).last as Map)['pool'] = 'orchard',
        (fields) => ((fields['inputs'] as List).first as Map)['value_zat'] = 0,
        (fields) =>
            ((fields['inputs'] as List).first as Map)['nullifier'] = [1],
        (fields) => (fields['required_signatures'] as List).removeLast(),
        (fields) =>
            ((fields['required_signatures'] as List).first
                    as Map)['action_index'] =
                ((((fields['required_signatures'] as List).first
                        as Map)['action_index']
                    as int) ^
                1),
        (fields) =>
            ((fields['required_signatures'] as List).last as Map)['pool'] =
                'orchard',
        (fields) => (fields['external'] as Map)['amount_zat'] = 0,
        (fields) => (fields['change'] as Map)['amount_zat'] = 1,
        (fields) => (fields['change'] as Map)['action_index'] =
            (fields['external'] as Map)['action_index'],
        (fields) => (fields['external'] as Map)['address'] = 'unsafe\naddress',
        (fields) => (fields['external'] as Map)['memo_kind'] = 'untrusted',
      ]) {
        final source = mixedPoolReviewFixture();
        mutate(source['review'] as Map<String, dynamic>);
        expect(() => MixedPoolReview.fromNative(source), throwsFormatException);
      }
    },
  );
}
