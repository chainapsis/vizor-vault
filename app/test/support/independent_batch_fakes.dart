import 'dart:convert';
import 'dart:io';

import 'package:vault/data/signer_network.dart';

Map<String, dynamic> independentBatchReview({int count = 3}) {
  final ordinary = jsonDecode(
    File('../fixtures/ordinary-send/native-review.json').readAsStringSync(),
  ) as Map<String, dynamic>..['network'] = kSignerNetwork;
  const amounts = [200000, 350000, 100000, 150000];
  const fee = 10000;
  final items = <Map<String, dynamic>>[];
  var recipientTotal = 0;
  for (var index = 0; index < count; index++) {
    final review = jsonDecode(jsonEncode(ordinary)) as Map<String, dynamic>;
    final amount = amounts[index];
    recipientTotal += amount;
    final external = review['external'] as Map<String, dynamic>;
    external['address'] = '${external['address']}$index';
    external['amount_zat'] = amount;
    final input = (review['inputs'] as List).single as Map<String, dynamic>;
    (input['nullifier'] as List)[0] = index + 1;
    final change = review['change'] as Map<String, dynamic>;
    change['address'] = '${change['address']}$index';
    change['amount_zat'] = 1000000 - amount - fee;
    review['fee_zat'] = fee;
    review['fee_above_standard'] = false;
    items.add({
      'index': index,
      'request_id': List<int>.filled(32, 0x10 + index),
      'request_digest': List<int>.filled(32, 0x20 + index),
      'review_hash': List<int>.filled(32, 0x30 + index),
      'effect_hash': List<int>.filled(32, 0x40 + index),
      'review': review,
    });
  }
  final feeTotal = fee * count;
  final batchDigestBytes = List<int>.filled(32, 0x51);
  return {
    'ok': true,
    'lifetime': {'kind': 'timed', 'remainingMs': 120000},
    'handle': 'a' * 64,
    'profile': 'independent_transaction_batch_v1',
    'batchDigest': _hex(batchDigestBytes),
    'reviewHash': 'b' * 64,
    'review': {
      'network': ordinary['network'],
      'account_commitment': ordinary['account_commitment'],
      'batch_id': List<int>.filled(32, 0x50),
      'batch_digest': batchDigestBytes,
      'items': items,
      'total_recipient_zat': recipientTotal,
      'total_fee_zat': feeTotal,
      'fee_above_standard': false,
      'total_debit_zat': recipientTotal + feeTotal,
    },
  };
}

Map<String, dynamic> mutableBatchCopy(Map<String, dynamic> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
