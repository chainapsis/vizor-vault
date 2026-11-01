import 'dart:convert';
import 'dart:io';

import 'package:vault/data/signer_network.dart';

Map<String, dynamic> multipleRecipientReview({int count = 3, String? handle}) {
  final ordinary = jsonDecode(
    File('../fixtures/ordinary-send/native-review.json').readAsStringSync(),
  ) as Map<String, dynamic>..['network'] = kSignerNetwork;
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
    'lifetime': {'kind': 'timed', 'remainingMs': 120000},
    'profile': 'multiple_recipient_v1',
    'handle': handle ?? 'a' * 64,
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
      'fee_above_standard': false,
      'recipient_total_zat': recipientTotal,
      'total_debit_zat': totalDebit,
      'expiry_height': ordinary['expiry_height'],
      'action_count': count + 1,
    },
  };
}

Map<String, dynamic> mutableReviewCopy(Map<String, dynamic> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
