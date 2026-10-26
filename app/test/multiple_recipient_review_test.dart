import 'package:vault/ui/copy/model_copy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/review.dart';

import 'support/multiple_recipient_fakes.dart';

void main() {
  test('accepts and freezes bounded multiple-recipient native review', () {
    for (final count in [2, 3, 4]) {
      final review = TransactionReview.fromNative(
        multipleRecipientReview(count: count),
      );
      expect(review.isMultipleRecipient, isTrue);
      expect(review.recipients, hasLength(count));
      expect(review.recipientTotalZat, greaterThan(0));
      expect(review.totalDebitZat, review.recipientTotalZat + review.feeZat);
      expect(review.recipientMemoText(1), r'Second\u202erecipient');
      expect(review.recipientMemoHex(0), hasLength(1024));
      expect(
        () => review.recipients.first['amount_zat'] = 1,
        throwsUnsupportedError,
      );
    }
  });

  test('accepts display order independent of PCZT action order', () {
    final value = multipleRecipientReview(count: 4);
    final fields = value['review'] as Map<String, dynamic>;
    final recipients = fields['recipients'] as List<dynamic>;
    for (var index = 0; index < recipients.length; index++) {
      (recipients[index] as Map<String, dynamic>)['action_index'] = index + 1;
    }
    (fields['change'] as Map<String, dynamic>)['action_index'] = 0;
    ((fields['inputs'] as List<dynamic>).single
            as Map<String, dynamic>)['action_index'] =
        1;

    final review = TransactionReview.fromNative(value);

    expect(review.recipients.map((recipient) => recipient['action_index']), [
      1,
      2,
      3,
      4,
    ]);
    expect(review.change['action_index'], 0);
  });

  test('rejects malformed multiple-recipient envelopes and profiles', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (value) => value.remove('profile'),
      (value) => value['profile'] = 'batch_v1',
      (value) => value['unexpected'] = true,
      (value) => (value['review'] as Map)['unexpected'] = true,
    ];
    for (final mutate in mutations) {
      final value = mutableReviewCopy(multipleRecipientReview());
      mutate(value);
      expect(
        () => TransactionReview.fromNative(value),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('rejects recipient counts outside the bounded profile', () {
    for (final count in [1, 5]) {
      expect(
        () =>
            TransactionReview.fromNative(multipleRecipientReview(count: count)),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('rejects malformed totals, actions, inputs, and change', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (review) => review['recipient_total_zat'] =
          (review['recipient_total_zat'] as int) + 1,
      (review) =>
          review['total_debit_zat'] = (review['total_debit_zat'] as int) + 1,
      (review) => review['action_count'] = 3,
      (review) => ((review['inputs'] as List).single as Map)['value_zat'] = 1,
      (review) =>
          ((review['recipients'] as List)[1] as Map)['action_index'] = 0,
      (review) => (review['change'] as Map)['action_index'] = 1,
      (review) =>
          ((review['recipients'] as List).first as Map)['action_index'] =
              review['action_count'],
      (review) => (review['change'] as Map)['action_index'] = -1,
      (review) {
        final change = review['change'] as Map;
        change['memo'] = [82, ...List<int>.filled(511, 0)];
        change['memo_kind'] = 'text';
      },
    ];
    for (final mutate in mutations) {
      final value = mutableReviewCopy(multipleRecipientReview());
      mutate(value['review'] as Map<String, dynamic>);
      expect(
        () => TransactionReview.fromNative(value),
        throwsA(isA<FormatException>()),
      );
    }
  });
}
