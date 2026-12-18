import 'dart:convert';
import 'dart:io';

import 'package:vizor_vault/core/review/native_signing_round_review.dart'
    show MemberReviewAmounts;
import 'package:vizor_vault/core/review/spend_review.dart';

import 'independent_native_review_fixtures.dart';

/// A distinct public Testnet recipient from the generated one-time review.
({String address, String receiverHex}) publicAlternateShieldedRecipient() {
  final fixture = independentNativeReview('mixed.json').review;
  final member = (fixture['content']['members'] as List).single;
  final output = (member['review']['outputs'] as List).firstWhere(
    (output) => output['role'] == 'external_payment',
  );
  return (
    address: output['address'] as String,
    receiverHex: output['receiver_hex'] as String,
  );
}

/// Public synthetic presentation facts. These are not signed SDK vectors or
/// evidence that native custody accepts the illustrated transaction shapes.
Map<String, dynamic> spendReviewFields(String scenario) {
  final legacy = jsonDecode(
    File('../fixtures/native-vault/native-review.json').readAsStringSync(),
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
    'address_source': 'standard',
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
  if (scenario == 'recipients-50') {
    // One transaction of a payment split into several: 50 recipients and
    // four change outputs, all Ironwood, funded by one Ironwood note. A Vizor
    // Wallet Gift Card group is one such payment.
    inputs = [input(10010000, 0)];
    outputs = [
      for (var index = 0; index < 50; index++)
        output(100000, index)
          ..['memo'] = [0xf6, ...List<int>.filled(511, 0)]
          ..['memo_kind'] = 'empty',
      for (var index = 50; index < 54; index++)
        output(1250000, index, role: 'owned_internal'),
    ];
  }
  if (scenario == 'three-mixed-recipients' ||
      scenario == 'fidelity-distinct-mixed-recipients') {
    outputs = [
      output(190000, 0),
      output(160000, 1),
      output(140000, 0, pool: 'transparent')
        ..['address_kind'] = 'transparent'
        ..['receiver_kind'] = 'transparent'
        ..['address'] = 'tmSyntheticPresentationAddress'
        ..['receiver'] = [
          0x76,
          0xa9,
          0x14,
          ...List<int>.filled(20, 1),
          0x88,
          0xac,
        ]
        ..['memo'] = null
        ..['memo_kind'] = 'none',
      output(500000, 2, role: 'owned_internal'),
    ];
  }
  if (scenario == 'fidelity-distinct-mixed-recipients') {
    final synthetic = publicAlternateShieldedRecipient();
    final hex = synthetic.receiverHex;
    final transparentReview = jsonDecode(
      File(
        '../fixtures/transparent-operations/ordinary-transparent-external-testnet/review.json',
      ).readAsStringSync(),
    ) as Map<String, dynamic>;
    List<int> memo(String text) {
      final body = utf8.encode(text);
      return [...body, ...List<int>.filled(512 - body.length, 0)];
    }

    outputs[0]
      ..['memo'] = memo('Studio deposit')
      ..['memo_kind'] = 'text';
    outputs[1]
      ..['address'] = synthetic.address
      ..['receiver'] = [
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]
      ..['memo'] = memo('Invoice 2041')
      ..['memo_kind'] = 'text';
    outputs[2]['address'] = transparentReview['recipient']['address'];
  }
  if (scenario.startsWith('quantum-safe')) {
    // A version 7 payment: Ironwood funds pay another wallet's Quantum-Safe
    // address and this vault's own one, which only signing can prove. The
    // -external and -own variants pay only one of them.
    Map<String, dynamic> quantumSafe(
      int value,
      int index,
      String role,
      int receiver,
    ) => {
      'pool': 'transparent',
      'action_index': index,
      'role': role,
      'address_kind': 'quantum_safe',
      'receiver_kind': 'quantum_safe',
      'address': 'utest1SyntheticQuantumSafePresentationAddress$index',
      'receiver': List<int>.filled(32, receiver),
      'amount_zat': value,
      'memo': null,
      'memo_kind': 'none',
    };
    outputs = switch (scenario) {
      'quantum-safe-external' => [
        quantumSafe(300000, 0, 'external_payment', 5),
        output(690000, 0, role: 'owned_internal'),
      ],
      'quantum-safe-own' => [
        quantumSafe(300000, 0, 'claimed_own_payment', 6),
        output(690000, 0, role: 'owned_internal'),
      ],
      _ => [
        quantumSafe(300000, 0, 'external_payment', 5),
        quantumSafe(200000, 1, 'claimed_own_payment', 6),
        output(490000, 0, role: 'owned_internal'),
      ],
    };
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
  for (final pool in ['orchard', 'ironwood', 'transparent']) {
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
    if (item['role'] == 'external_payment' ||
        item['role'] == 'claimed_own_payment') {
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
    'transaction_version': scenario.startsWith('quantum-safe') ? 7 : 6,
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
    'opaque_zero_outputs': <Object>[],
    'pool_balances': balances,
    'fee_zat': 10000,
    'conventional_fee_zat': 10000,
    'fee_above_standard': false,
    'change_index_unusual': false,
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

/// Amounts for a hand-built review that never passed through Rust.
///
/// Production reads Rust's `amounts` from the native round review
/// (`member_amounts` in crates/vault-mobile/src/spend_api/presentation.rs);
/// the review display fixtures pin that value. This oracle mirrors it only so
/// synthetic widget fixtures can supply the same number.
MemberReviewAmounts? syntheticMemberAmounts(SpendReview? review) {
  if (review == null) return null;
  int sum(Iterable<SpendOutput> outputs) =>
      outputs.fold(0, (total, output) => total + output.amountZat);
  final move = review.isShieldedSaplingMove;
  final destinations = review.paymentDestinations;
  final paying = destinations.where((output) => output.role.paysRecipient);
  final change = sum(
    review.outputs.where(
      (output) => output.role == SpendOutputRole.ownedInternal,
    ),
  );
  final shown = move
      ? review.outputs.any((output) => output.amountZat > 0)
      : destinations.isNotEmpty;
  return MemberReviewAmounts(
    destinationZat: paying.isNotEmpty
        ? sum(paying)
        : move || destinations.isEmpty
        ? sum(review.outputs)
        : sum(destinations),
    changeZat: change,
    retainedZat: move ? sum(review.outputs) : change,
    unlistedChangeZat: shown && !move ? change : 0,
  );
}

int syntheticRetainedZat(SpendReview review) =>
    syntheticMemberAmounts(review)!.retainedZat;
