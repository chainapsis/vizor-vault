import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/review.dart';

Map<String, dynamic> multipleRecipientReview({int count = 3}) {
  final ordinary = jsonDecode(
    File('../fixtures/ordinary-send/review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final manifest = jsonDecode(
    File('../fixtures/ordinary-send/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final template = ordinary['external'] as Map<String, dynamic>;
  final recipients = <Map<String, dynamic>>[];
  var recipientTotal = 0;
  for (var index = 0; index < count; index++) {
    final amount = (index + 1) * 100000;
    recipientTotal += amount;
    final memoText = index == 1
        ? 'Second\u202erecipient'
        : 'Recipient ${index + 1}';
    final memo = utf8.encode(memoText);
    recipients.add({
      ...template,
      'action_index': index,
      'address': '${template['address']}$index',
      'receiver': List<int>.filled(43, index + 1),
      'amount_zat': amount,
      'memo': [...memo, ...List<int>.filled(512 - memo.length, 0)],
      'memo_kind': 'text',
    });
  }
  const fee = 25000;
  const changeAmount = 500000;
  final totalDebit = recipientTotal + fee;
  final input = Map<String, dynamic>.from(
    (ordinary['inputs'] as List).single as Map<String, dynamic>,
  )..['value_zat'] = totalDebit + changeAmount;
  final change =
      Map<String, dynamic>.from(ordinary['change'] as Map<String, dynamic>)
        ..['action_index'] = count
        ..['amount_zat'] = changeAmount;
  return {
    'ok': true,
    'profile': 'multiple_recipient_v1',
    'handle': 'a' * 64,
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
    'review': {
      'network': ordinary['network'],
      'account_commitment': ordinary['account_commitment'],
      'transaction_version': ordinary['transaction_version'],
      'consensus_branch_id': ordinary['consensus_branch_id'],
      'pool': ordinary['pool'],
      'inputs': [input],
      'recipients': recipients,
      'change': change,
      'fee_zat': fee,
      'recipient_total_zat': recipientTotal,
      'total_debit_zat': totalDebit,
      'expiry_height': ordinary['expiry_height'],
      'action_count': count + 1,
    },
  };
}

Map<String, dynamic> mutableCopy(Map<String, dynamic> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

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

  test('rejects malformed multiple-recipient envelopes and profiles', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (value) => value.remove('profile'),
      (value) => value['profile'] = 'batch_v1',
      (value) => value['unexpected'] = true,
      (value) => (value['review'] as Map)['unexpected'] = true,
    ];
    for (final mutate in mutations) {
      final value = mutableCopy(multipleRecipientReview());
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
      (review) {
        final change = review['change'] as Map;
        change['memo'] = [82, ...List<int>.filled(511, 0)];
        change['memo_kind'] = 'text';
      },
    ];
    for (final mutate in mutations) {
      final value = mutableCopy(multipleRecipientReview());
      mutate(value['review'] as Map<String, dynamic>);
      expect(
        () => TransactionReview.fromNative(value),
        throwsA(isA<FormatException>()),
      );
    }
  });
}
