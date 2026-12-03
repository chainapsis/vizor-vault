import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/sapling_payment_display_fixtures.dart';

Map<String, dynamic> _member() =>
    publicSaplingPaymentReview(
          'external-ironwood',
        )['content']['members'][0]['review']
        as Map<String, dynamic>;

List<Map<String, dynamic>> _items(Map<String, dynamic> value, String key) =>
    (value[key] as List).cast<Map<String, dynamic>>();

// Constructed parser-contract JSON, not Rust-produced admission evidence.
// Counts cannot prove which private native Action qualifies as a counterpart.
Map<String, dynamic> _contract({
  int actions = 2,
  int positiveRequiredInputs = 2,
  int opaqueCount = 2,
  bool zeroInputsRequired = false,
}) {
  final value = _member();
  final inputs = _items(value, 'inputs');
  final template = inputs.first;
  for (var index = 0; index < actions; index++) {
    final positive = index < positiveRequiredInputs;
    inputs.add({
      ...template,
      'pool': 'orchard',
      'action_index': index,
      'value_zat': positive ? 1000 : 0,
      'nullifier': List.filled(
        32,
        index + 1,
      ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
      'authorization': positive || zeroInputsRequired
          ? 'required'
          : 'preauthorized_dummy',
    });
  }
  final orchardInput = positiveRequiredInputs * 1000;
  final payment = _items(
    value,
    'outputs',
  ).singleWhere((output) => output['amount_zat'] != 0);
  final extraFee = actions * 5000;
  payment['amount_zat'] =
      (payment['amount_zat'] as int) + orchardInput - extraFee;
  value['fee_zat'] = (value['fee_zat'] as int) + extraFee;
  value['conventional_fee_zat'] = value['fee_zat'];
  value['external_payment_zat'] = payment['amount_zat'];
  value['external_debit_zat'] =
      (value['external_debit_zat'] as int) + orchardInput;
  for (final balance in _items(value, 'pool_balances')) {
    if (balance['pool'] == 'orchard') {
      balance['input_zat'] = orchardInput;
      balance['net_zat'] = orchardInput;
    } else if (balance['pool'] == 'ironwood') {
      balance['output_zat'] = payment['amount_zat'];
      balance['net_zat'] = -(payment['amount_zat'] as int);
    }
  }
  _items(
    value,
    'action_counts',
  ).singleWhere((count) => count['pool'] == 'orchard')['actions'] = actions;
  final signatures = _items(value, 'required_signatures');
  for (var index = 0; index < actions; index++) {
    if (index < positiveRequiredInputs || zeroInputsRequired) {
      signatures.add({'pool': 'orchard', 'action_index': index});
    }
  }
  value['resource_usage']['total_actions'] = 4 + actions;
  value['resource_usage']['required_signatures'] = signatures.length;
  value['opaque_zero_outputs'] = [
    if (opaqueCount > 0) {'pool': 'orchard', 'count': opaqueCount},
  ];
  return value;
}

NativeSpendReview _decode(Map<String, dynamic> value) {
  List<int> bytes(String field) {
    final hex = value[field] as String;
    return [
      for (var index = 0; index < hex.length; index += 2)
        int.parse(hex.substring(index, index + 2), radix: 16),
    ];
  }

  return NativeSpendReview.decodeRoundMemberJson(
    jsonEncode(value),
    identity: NativeSpendReviewIdentity(
      requestId: bytes('request_id'),
      requestDigest: bytes('request_digest'),
      accountCommitment: bytes('account_commitment'),
      reviewHash: bytes('review_hash'),
      effectHash: bytes('effect_hash'),
      shieldedSighash: bytes('shielded_sighash'),
    ),
  );
}

void main() {
  test('contract controls retain valid accounting and signature metadata', () {
    expect(_decode(_member()).review.hasSaplingSpends, isTrue);
    for (final value in [
      _contract(opaqueCount: 0),
      _contract(opaqueCount: 0, positiveRequiredInputs: 0),
      _contract(
        opaqueCount: 0,
        positiveRequiredInputs: 0,
        zeroInputsRequired: true,
      ),
      _contract(opaqueCount: 0, positiveRequiredInputs: 1),
    ]) {
      final review = _decode(value).review;
      expect(review.hasSaplingSpends, isTrue);
      expect(review.opaqueZeroOutputs, isEmpty);
      expect(review.outputs, hasLength(4));
    }
  });

  for (final count in [1, 2]) {
    test('contract accepts $count in-bound opaque Orchard counterparts', () {
      final value = _contract(opaqueCount: count);
      final expectedOutputs = _decode(_contract(opaqueCount: 0)).review.outputs;
      final review = _decode(value).review;
      expect(review.hasSaplingSpends, isTrue);
      expect(review.opaqueZeroOutputs.single.pool, SpendPool.orchard);
      expect(review.opaqueZeroOutputs.single.count, count);
      expect(review.outputs, hasLength(expectedOutputs.length));
      expect(
        review.outputs.map(
          (output) => [
            output.pool,
            output.actionIndex,
            output.address,
            output.amountZat,
            output.memo?.bytes,
          ],
        ),
        expectedOutputs.map(
          (output) => [
            output.pool,
            output.actionIndex,
            output.address,
            output.amountZat,
            output.memo?.bytes,
          ],
        ),
      );
      expect(
        review.outputs.where((output) => output.pool == SpendPool.orchard),
        isEmpty,
      );
      // Both counts are only in-bound shapes, not exact native projections.
    });
  }

  test('contract rejects any opaque Ironwood with Sapling', () {
    final value = _contract(opaqueCount: 0);
    _items(value, 'outputs').removeWhere(
      (output) => output['pool'] == 'ironwood' && output['amount_zat'] == 0,
    );
    expect(_decode(value).review.outputs, hasLength(3));
    value['opaque_zero_outputs'] = [
      {'pool': 'ironwood', 'count': 1},
    ];
    expect(() => _decode(value), throwsFormatException);
  });

  test('contract rejects Orchard count above positive Required inputs', () {
    final value = _contract(positiveRequiredInputs: 1);
    expect(() => _decode(value), throwsFormatException);
  });

  for (final required in [false, true]) {
    test(
      'contract rejects zero ${required ? 'Required' : 'preauthorized'} inputs',
      () {
        final value = _contract(
          positiveRequiredInputs: 0,
          zeroInputsRequired: required,
          opaqueCount: 1,
        );
        expect(() => _decode(value), throwsFormatException);
      },
    );
  }

  test('contract rejects opaque count without Orchard input Actions', () {
    final value = _contract(
      actions: 0,
      positiveRequiredInputs: 0,
      opaqueCount: 1,
    );
    expect(() => _decode(value), throwsFormatException);
  });

  test('contract rejects opaque count above Orchard Action capacity', () {
    expect(() => _decode(_contract(opaqueCount: 3)), throwsFormatException);
  });

  test('contract includes reviewed Orchard outputs in the Action bound', () {
    final value = _contract();
    final outputs = _items(value, 'outputs');
    outputs.add({...outputs.first, 'pool': 'orchard'});
    expect(() => _decode(value), throwsFormatException);
  });

  for (final opaque in [
    [
      {'pool': 'sapling', 'count': 1},
    ],
    [
      {'pool': 'transparent', 'count': 1},
    ],
    [
      {'pool': 'unknown', 'count': 1},
    ],
    [
      {'pool': 'orchard', 'count': 0},
    ],
    [
      {'pool': 'orchard', 'count': -1},
    ],
    [
      {'pool': 'orchard', 'count': '1'},
    ],
    [
      {'pool': 'orchard', 'count': 1},
      {'pool': 'orchard', 'count': 1},
    ],
  ]) {
    test('contract rejects malformed or duplicate opaque pools $opaque', () {
      final value = _contract()..['opaque_zero_outputs'] = opaque;
      expect(() => _decode(value), throwsFormatException);
    });
  }
}
