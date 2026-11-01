import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart';

import 'support/independent_batch_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  test('requires a native boolean and the any-child fee warning aggregate', () {
    final native = independentBatchReview(count: 2);
    final content = native['review'] as Map;
    final items = content['items'] as List;
    (items.first['review'] as Map)['fee_above_standard'] = true;
    content['fee_above_standard'] = true;
    final review = IndependentBatchReview.fromNative(native);
    expect(review.feeAboveStandard, isTrue);
    expect(review.items.map((item) => item.feeAboveStandard), [true, false]);
    // Synthetic presentation control: the flag is not derived from fee totals.
    expect(review.totalFeeZat, 20000);
    content['fee_above_standard'] = false;
    expect(
      () => IndependentBatchReview.fromNative(native),
      throwsFormatException,
    );
    for (final bad in [null, 0, 1, 'true']) {
      content['fee_above_standard'] = bad;
      expect(
        () => IndependentBatchReview.fromNative(native),
        throwsFormatException,
      );
    }
    content.remove('fee_above_standard');
    expect(
      () => IndependentBatchReview.fromNative(native),
      throwsFormatException,
    );
    content['fee_above_standard'] = true;
    for (final bad in [null, 0, 1, 'true']) {
      (items.first['review'] as Map)['fee_above_standard'] = bad;
      expect(
        () => IndependentBatchReview.fromNative(native),
        throwsFormatException,
      );
    }
  });

  test('accepts and freezes the complete ordered independent batch', () {
    for (final count in [2, 3, 4]) {
      final native = independentBatchReview(count: count);
      final review = IndependentBatchReview.fromNative(native);
      expect(review.items, hasLength(count));
      expect(
        review.items.indexed.every((entry) => entry.$2.index == entry.$1),
        isTrue,
      );
      expect(
        review.totalDebitZat,
        review.totalRecipientZat + review.totalFeeZat,
      );
      expect(review.batchDigest, '51' * 32);
      expect(review.items.first.memoText, contains('Seal'));
      expect(review.items.first.memoHex, hasLength(1024));
      expect(review.items.first.requestDigestHex, '20' * 32);
      expect(
        () => review.items.first.fields['fee_zat'] = 1,
        throwsUnsupportedError,
      );
    }
  });

  test('generic parser preserves ordinary and selects the batch variant', () {
    expect(
      reviewedOperationFromNative(requestReviewFixture('c' * 64)),
      isA<TransactionReview>(),
    );
    expect(
      reviewedOperationFromNative(independentBatchReview()),
      isA<IndependentBatchReview>(),
    );
  });

  test('shared native factory validates a bare batch review', () {
    final envelope = independentBatchReview();
    final review = IndependentBatchReview.fromSharedNative(
      handle: envelope['handle'] as String,
      batchDigest: envelope['batchDigest'] as String,
      reviewHash: envelope['reviewHash'] as String,
      review: envelope['review'],
    );

    expect(review.items, hasLength(3));
    expect(review.batchDigest, '51' * 32);
    expect(review.totalDebitZat, 680000);
    expect(
      () => (review.fields['items'] as List).add(<String, Object?>{}),
      throwsUnsupportedError,
    );
  });

  test('rejects malformed parent envelopes, bindings and item counts', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (value) => value.remove('profile'),
      (value) => value['profile'] = 'multiple_recipient_v1',
      (value) => value['requestDigest'] = 'c' * 64,
      (value) => value['batchDigest'] = 'C' * 64,
      (value) => value['reviewHash'] = 'b' * 63,
      (value) => (value['review'] as Map)['unexpected'] = true,
      (value) => (value['review'] as Map)['items'] = [
        ((value['review'] as Map)['items'] as List).first,
      ],
      (value) => (value['review'] as Map)['items'] = [
        ...((value['review'] as Map)['items'] as List),
        ...((value['review'] as Map)['items'] as List).take(2),
      ],
      (value) => ((value['review'] as Map)['batch_digest'] as List)[0] = 0,
    ];
    for (final mutate in mutations) {
      final value = mutableBatchCopy(independentBatchReview());
      mutate(value);
      expect(
        () => IndependentBatchReview.fromNative(value),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('rejects wrong order, totals, digests, topology and account', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (review) => ((review['items'] as List)[1] as Map)['index'] = 0,
      (review) => review['total_recipient_zat'] =
          (review['total_recipient_zat'] as int) + 1,
      (review) =>
          review['total_fee_zat'] = (review['total_fee_zat'] as int) + 1,
      (review) =>
          review['total_debit_zat'] = (review['total_debit_zat'] as int) + 1,
      (review) => ((review['items'] as List)[1] as Map)['request_digest'] =
          ((review['items'] as List).first as Map)['request_digest'],
      (review) =>
          (((review['items'] as List)[1] as Map)['review'] as Map)['inputs'] =
              ((((review['items'] as List).first as Map)['review']
                  as Map)['inputs']),
      (review) =>
          ((((review['items'] as List)[1] as Map)['review']
                      as Map)['account_commitment']
                  as List)[0] =
              255,
      (review) =>
          ((((review['items'] as List)[1] as Map)['review'] as Map)['change']
                  as Map)['memo_kind'] =
              'text',
      (review) =>
          ((((review['items'] as List)[1] as Map)['review'] as Map)['external']
                  as Map)['action_index'] =
              1,
    ];
    for (final mutate in mutations) {
      final value = mutableBatchCopy(independentBatchReview());
      mutate(value['review'] as Map<String, dynamic>);
      expect(
        () => IndependentBatchReview.fromNative(value),
        throwsA(isA<FormatException>()),
      );
    }
  });
}
