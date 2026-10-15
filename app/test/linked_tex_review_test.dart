import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/review.dart';

import 'support/linked_tex_fakes.dart';

void main() {
  test(
    'keeps one immutable review for the complete funding and payment pair',
    () {
      final source = linkedTexReviewFixture();
      final review = reviewedOperationFromNative(source) as LinkedTexReview;
      expect(review.fundingInputZat, 100000);
      expect(review.ephemeralValueZat, 85000);
      expect(review.recipientValueZat, 75000);
      expect(review.fundingFeeZat, 15000);
      expect(review.paymentFeeZat, 10000);
      expect(review.totalFeeZat, 25000);
      expect(review.totalDebitZat, 100000);
      (source['review'] as Map)['payment_fee_zat'] = 1;
      expect(review.paymentFeeZat, 10000);
      expect(
        () => review.fields['total_debit_zat'] = 1,
        throwsUnsupportedError,
      );
      expect(
        () => (review.fields['account_commitment'] as List)[0] = 0,
        throwsUnsupportedError,
      );
      expect(
        () => TransactionReview.fromNative(linkedTexReviewFixture()),
        throwsFormatException,
      );
      expect(
        () => IndependentBatchReview.fromNative(linkedTexReviewFixture()),
        throwsFormatException,
      );
    },
  );

  test('rejects profile crossovers, invented ordinary bindings and malformed identities', () {
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (value) => value.remove('profile'),
      (value) => value['profile'] = 'ordinary_v1',
      (value) => value['profile'] = 'mixed_pool_v1',
      (value) => value['profile'] = 'independent_transaction_batch_v1',
      (value) => value['requestDigest'] = 'c' * 64,
      (value) => value['effectHash'] = 'c' * 64,
      (value) => value['batchDigest'] = 'c' * 64,
      (value) => value['linkedDigest'] = 'A' * 64,
      (value) => value['reviewHash'] = 'a' * 63,
      (value) => value['handle'] = true,
      (value) => value['ok'] = 1,
    ]) {
      final source = linkedTexReviewFixture();
      mutate(source);
      expect(() => LinkedTexReview.fromNative(source), throwsFormatException);
    }
  });

  test('rejects altered dependencies, amounts, network and native presentation shape', () {
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (fields) => fields['network'] = 'mainnet',
      (fields) => fields['extra'] = true,
      (fields) => fields['expiry_height'] = 1.0,
      (fields) => fields['ephemeral_index'] = 0x80000000,
      (fields) => fields['ephemeral_output_index'] = 1,
      (fields) => fields['funding_input_zat'] = 100001,
      (fields) => fields['shielded_change_zat'] = 1,
      (fields) => fields['ephemeral_value_zat'] = 85001,
      (fields) => fields['funding_fee_zat'] = 15001,
      (fields) => fields['payment_fee_zat'] = -1,
      (fields) => fields['recipient_value_zat'] = 75001,
      (fields) => fields['total_debit_zat'] = 99999,
      (fields) => fields['payment_fee_zat'] = 10000.0,
      (fields) => fields['recipient_tex_address'] = 'zcash:tex1invalid',
      (fields) => fields['recipient_tex_address'] = 'textest1INVALID',
      (fields) => fields['recipient_p2pkh_hash'] = List.filled(19, 4),
      (fields) => fields['account_commitment'] = List.filled(32, 256),
    ]) {
      final source = linkedTexReviewFixture();
      mutate(source['review'] as Map<String, dynamic>);
      expect(() => LinkedTexReview.fromNative(source), throwsFormatException);
    }
  });

  test(
    'retains actual variable fees while preserving both transaction balances',
    () {
      final source = linkedTexReviewFixture();
      (source['review'] as Map<String, dynamic>).addAll({
        'funding_input_zat': 120000,
        'shielded_change_zat': 10000,
        'ephemeral_value_zat': 90000,
        'funding_fee_zat': 20000,
        'payment_fee_zat': 15000,
        'total_debit_zat': 110000,
      });
      final review = LinkedTexReview.fromNative(source);
      expect(review.totalFeeZat, 35000);
      expect(review.totalDebitZat, 110000);
      expect(review.recipientValueZat, 75000);
    },
  );
}
