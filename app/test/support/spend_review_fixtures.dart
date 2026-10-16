import 'dart:convert';
import 'dart:io';

import 'package:seal/data/spend_review.dart';

/// Public synthetic presentation facts. These are not signed SDK vectors or
/// evidence that native custody accepts the illustrated transaction shapes.
Map<String, dynamic> spendReviewFields(String scenario) {
  final legacy = jsonDecode(
    File('../fixtures/native-vault/review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final external = legacy['external'] as Map<String, dynamic>;
  final change = legacy['change'] as Map<String, dynamic>;
  List<int> bytes(int value) => List<int>.filled(32, value);
  Map<String, dynamic> input(
    int value,
    int index, {
    String pool = 'ironwood',
  }) => {
    'pool': pool,
    'action_index': index,
    'value_zat': value,
    'nullifier': bytes(index + (pool == 'orchard' ? 50 : 10)),
    'randomized_key': bytes(index + 20),
    'authorization': 'required',
  };
  Map<String, dynamic> output(
    int value,
    int index, {
    String role = 'external_payment',
    String pool = 'ironwood',
  }) => {
    'pool': pool,
    'action_index': index,
    'role': role,
    'address_kind': 'unified',
    'receiver_kind': 'orchard',
    'address': role == 'owned_internal'
        ? change['address']
        : external['address'],
    'receiver': List<int>.from(external['receiver'] as List),
    'amount_zat': value,
    'memo': role == 'owned_internal'
        ? [0xf6, ...List<int>.filled(511, 0)]
        : List<int>.from(external['memo'] as List),
    'memo_kind': role == 'owned_internal' ? 'empty' : external['memo_kind'],
  };

  var inputs = [input(1000000, 0)];
  var outputs = [output(200000, 0), output(790000, 1, role: 'owned_internal')];
  if (scenario == 'max-no-change') outputs = [output(990000, 0)];
  if (scenario == 'tiny-amount') {
    outputs = [output(1, 0), output(989999, 1, role: 'owned_internal')];
  }
  if (scenario == 'full-precision' || scenario == 'large-amount') {
    final amount = scenario == 'large-amount' ? 2099999999990000 : 123456789;
    inputs = [input(amount + 10000, 0)];
    outputs = [output(amount, 0)];
  }
  if (scenario == 'transparent-output') {
    outputs[0]
      ..['pool'] = 'transparent'
      ..['address_kind'] = 'transparent'
      ..['receiver_kind'] = 'transparent'
      ..['receiver'] = [
        0x76,
        0xa9,
        0x14,
        ...List<int>.filled(20, 1),
        0x88,
        0xac,
      ]
      ..['address'] = 'tmSyntheticPresentationAddress'
      ..['memo'] = null
      ..['memo_kind'] = 'none';
  }
  if (scenario == 'sapling-output') {
    outputs[0]
      ..['pool'] = 'sapling'
      ..['address_kind'] = 'sapling'
      ..['receiver_kind'] = 'sapling'
      ..['address'] = 'ztestsapling1syntheticpresentation';
  }
  if (scenario == 'empty-memo') {
    outputs[0]
      ..['memo'] = [0xf6, ...List<int>.filled(511, 0)]
      ..['memo_kind'] = 'empty';
  }
  if (scenario == 'binary-memo') {
    outputs[0]
      ..['memo'] = [0xf5, ...List<int>.filled(511, 3)]
      ..['memo_kind'] = 'arbitrary';
  }
  if (scenario == 'self') outputs[0]['role'] = 'owned_external_payment';
  if (scenario == 'multiple-inputs') {
    inputs = [input(300000, 0), input(700000, 1)];
  }
  if (scenario == 'multiple-change') {
    outputs = [
      output(200000, 0),
      output(390000, 1, role: 'owned_internal'),
      output(400000, 2, role: 'owned_internal'),
    ];
  }
  if (scenario == 'many-recipients') {
    outputs = [
      for (var index = 0; index < 8; index++) output(10000, index),
      output(910000, 8, role: 'owned_internal'),
    ];
  }
  if (scenario == 'mixed-pools') {
    inputs = [input(500000, 0, pool: 'orchard'), input(500000, 0)];
    outputs = [
      output(200000, 0),
      output(390000, 0, role: 'owned_internal', pool: 'orchard'),
      output(400000, 1, role: 'owned_internal'),
    ];
  }
  if (scenario == 'pool-movement' || scenario == 'dependent') {
    inputs = [input(1000000, 0, pool: 'orchard')];
    outputs = [output(990000, 0, role: 'owned_internal')];
  }
  if (scenario.startsWith('migration-')) {
    inputs = [input(1000000, 0, pool: 'orchard')];
    outputs = [output(990000, 0, role: 'owned_internal')];
    switch (scenario) {
      case 'migration-mixed-inputs':
        inputs = [input(500000, 0, pool: 'orchard'), input(500000, 0)];
      case 'migration-multiple-outputs':
        outputs = [
          output(490000, 0, role: 'owned_internal'),
          output(500000, 1, role: 'owned_internal'),
        ];
      case 'migration-external':
        outputs.single['role'] = 'external_payment';
      case 'migration-owned-external':
        outputs.single['role'] = 'owned_external_payment';
      case 'migration-orchard-output':
        outputs.single['pool'] = 'orchard';
      case 'migration-ironwood-input':
        inputs.single['pool'] = 'ironwood';
      case 'migration-zero-required':
        inputs.add(input(0, 1, pool: 'orchard'));
      case 'migration-full-precision':
        inputs = [input(14222510001, 0, pool: 'orchard')];
        outputs = [output(14222500001, 0, role: 'owned_internal')];
    }
  }

  var payment = 0;
  var nonOwnedPayment = 0;
  final balances = <Map<String, dynamic>>[];
  final actions = <Map<String, dynamic>>[];
  for (final pool in ['orchard', 'ironwood', 'transparent', 'sapling']) {
    final poolInputs = inputs.where((item) => item['pool'] == pool);
    final poolOutputs = outputs.where((item) => item['pool'] == pool);
    final inputTotal = poolInputs.fold<int>(
      0,
      (sum, item) => sum + (item['value_zat'] as int),
    );
    final outputTotal = poolOutputs.fold<int>(
      0,
      (sum, item) => sum + (item['amount_zat'] as int),
    );
    balances.add({
      'pool': pool,
      'input_zat': inputTotal,
      'output_zat': outputTotal,
      'net_zat': inputTotal - outputTotal,
    });
    var count = 0;
    if (pool == 'orchard' || pool == 'ironwood') {
      for (final item in [...poolInputs, ...poolOutputs]) {
        final needed = (item['action_index'] as int) + 1;
        if (needed > count) count = needed;
      }
    } else {
      count = poolInputs.length > poolOutputs.length
          ? poolInputs.length
          : poolOutputs.length;
    }
    actions.add({'pool': pool, 'actions': count});
  }
  for (final item in outputs) {
    if (item['role'] != 'owned_internal') payment += item['amount_zat'] as int;
    if (item['role'] == 'external_payment') {
      nonOwnedPayment += item['amount_zat'] as int;
    }
  }
  // Each shielded action has an input record, including native-verified
  // preauthorized padding. Only required inputs appear in the signature set.
  for (final action in actions) {
    final pool = action['pool'] as String;
    if (pool != 'orchard' && pool != 'ironwood') continue;
    for (var index = 0; index < (action['actions'] as int); index++) {
      if (!inputs.any(
        (item) => item['pool'] == pool && item['action_index'] == index,
      )) {
        inputs.add(
          input(0, index, pool: pool)
            ..['authorization'] = 'preauthorized_dummy',
        );
      }
    }
  }
  final required = inputs
      .where((item) => item['authorization'] == 'required')
      .toList();
  final effect = bytes(4);
  final sighash = bytes(5);
  return {
    'schema_version': 2,
    'request_id': bytes(1),
    'request_digest': bytes(2),
    'network': 'testnet',
    'account_commitment': bytes(3),
    'transaction_version': 6,
    'consensus_branch_id': 0x37a5165b,
    'expiry_height': 10000050,
    'scope': scenario == 'dependent'
        ? {
            'dependent': {
              'plan': {
                'operation_id': bytes(6),
                'parent_effect_hashes': [bytes(7)],
                'stage_index': 1,
                'part_index': 2,
                'scheduled_height': 10000020,
                'target_height': 10000030,
                'approved_effect_hash': effect,
                'approved_sighash': sighash,
                'allowed_anchor_updates': [
                  {
                    'pool': inputs.first['pool'],
                    'action_index': inputs.first['action_index'],
                    'nullifier': inputs.first['nullifier'],
                  },
                ],
              },
              'approval_record_digest': bytes(8),
            },
          }
        : 'single',
    'effect_hash': effect,
    'shielded_sighash': sighash,
    'inputs': inputs,
    'outputs': outputs,
    'pool_balances': balances,
    'fee_zat': 10000,
    'conventional_fee_zat': 10000,
    'fee_overpay_zat': 0,
    'external_payment_zat': payment,
    'external_debit_zat': nonOwnedPayment + 10000,
    'required_signatures': [
      for (final item in required)
        {'pool': item['pool'], 'action_index': item['action_index']},
    ],
    'action_counts': actions,
    'resource_usage': {
      'signer_pczt_bytes': 1024 + 800 * outputs.length + 256 * inputs.length,
      'review_cbor_bytes': 1024 + 800 * outputs.length + 256 * inputs.length,
      'total_actions': actions.fold<int>(
        0,
        (sum, item) => sum + (item['actions'] as int),
      ),
      'required_signatures': required.length,
    },
  };
}

SpendReview spendReviewFixture(String scenario) =>
    SpendReview.fromVerifiedFacts(spendReviewFields(scenario));
