import 'dart:convert';

import 'package:vizor_vault/core/qr/response_limits.dart';

import 'synthetic_round_amounts.dart';

/// Repeats a single independent member for bounded rendering tests only.
/// This projection is not a native-admitted operation or capacity measurement.
Map<String, dynamic> repeatIndependentRoundMembers(
  Map<String, dynamic> source, {
  required int count,
}) {
  RangeError.checkValueInInterval(count, 1, ResponseLimits.maximumMembers);
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final content = result['content'] as Map<String, dynamic>;
  final original = (content['members'] as List).single as Map<String, dynamic>;
  result['member_count'] = count;
  final display = content['presentation'] as Map<String, dynamic>;
  for (final key in ['headline_zat', 'recipient_count']) {
    display[key] = (display[key] as int) * count;
  }
  content['members'] = [
    for (var index = 0; index < count; index++) {...original, 'ordinal': index},
  ];
  for (final key in ['fee_zat', 'total_leaving_zat']) {
    content[key] = (content[key] as int) * count;
  }
  for (final value in content['pools'] as List) {
    final pool = value as Map<String, dynamic>;
    for (final key in [
      'input_zat',
      'owned_output_zat',
      'external_output_zat',
    ]) {
      pool[key] = (pool[key] as int) * count;
    }
    pool['net_zat'] = (int.parse(pool['net_zat'] as String) * count).toString();
  }
  return withSyntheticRoundAmounts(result);
}

/// Existing public shielding projection for presentation only, never admission.
Map<String, dynamic> shieldingRoundForDisplay(Map<String, dynamic> source) {
  final content = Map<String, dynamic>.from(source['content'] as Map);
  final member = Map<String, dynamic>.from(
    (content['members'] as List).single as Map,
  );
  final review = Map<String, dynamic>.from(member['review'] as Map);
  final inputs = (review['inputs'] as List)
      .map((value) => Map<String, dynamic>.from(value as Map))
      .toList();
  inputs.singleWhere(
    (input) => input['authorization'] == 'required',
  )['value_zat'] = 900000;
  review
    ..['inputs'] = inputs
    ..['transparent_inputs'] = [
      {
        'action_index': 0,
        'prevout_txid': '01' * 32,
        'prevout_index': 0,
        'value_zat': 100000,
        'pubkey': '02' * 33,
        'scope': 'external',
        'child_index': 0,
        'sighash_type': 1,
        'sighash': '03' * 32,
      },
    ]
    ..['outputs'] = [
      Map<String, dynamic>.from((review['outputs'] as List).last as Map)
        ..['amount_zat'] = 990000,
    ]
    ..['external_payment_zat'] = 0
    ..['external_debit_zat'] = 10000
    ..['pool_balances'] = [
      for (final value in review['pool_balances'] as List)
        () {
          final balance = Map<String, dynamic>.from(value as Map);
          if (balance['pool'] == 'transparent') {
            balance
              ..['input_zat'] = 100000
              ..['net_zat'] = 100000;
          } else if (balance['pool'] == 'ironwood') {
            balance
              ..['input_zat'] = 900000
              ..['output_zat'] = 990000
              ..['net_zat'] = -90000;
          }
          return balance;
        }(),
    ]
    ..['required_signatures'] = [
      ...(review['required_signatures'] as List),
      {'pool': 'transparent', 'action_index': 0},
    ]
    ..['action_counts'] = [
      for (final value in review['action_counts'] as List)
        () {
          final count = Map<String, dynamic>.from(value as Map);
          if (count['pool'] == 'transparent') count['actions'] = 1;
          return count;
        }(),
    ];
  final resources = Map<String, dynamic>.from(review['resource_usage'] as Map)
    ..['total_actions'] = 3
    ..['required_signatures'] = 2;
  review['resource_usage'] = resources;
  member['review'] = review;
  content
    ..['fee_zat'] = 10000
    ..['presentation'] = {
      'action': 'shielding',
      'headline_zat': 90000,
      'recipient_count': 0,
    }
    ..['total_leaving_zat'] = 10000
    ..['members'] = [member]
    ..['pools'] = [
      for (final value in content['pools'] as List)
        () {
          final pool = Map<String, dynamic>.from(value as Map);
          if (pool['pool'] == 'transparent') {
            pool
              ..['input_zat'] = 100000
              ..['net_zat'] = '100000';
          } else if (pool['pool'] == 'ironwood') {
            pool
              ..['input_zat'] = 900000
              ..['owned_output_zat'] = 990000
              ..['external_output_zat'] = 0
              ..['net_zat'] = '-90000';
          }
          return pool;
        }(),
    ];
  source['content'] = content;
  return withSyntheticRoundAmounts(source);
}

/// Creates a bounded multi-member public shielding display projection.
/// Native admission is established separately; this only varies verified
/// presentation facts for widget and capture coverage.
Map<String, dynamic> shieldingRoundMembersForDisplay(
  Map<String, dynamic> source, {
  required int count,
}) => repeatIndependentRoundMembers(
  shieldingRoundForDisplay(source),
  count: count,
);

/// Converts the shielding display projection to a shielded-pool internal move.
Map<String, dynamic> internalMoveRoundMembersForDisplay(
  Map<String, dynamic> source, {
  required int count,
}) {
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final content = result['content'] as Map<String, dynamic>;
  final member = (content['members'] as List).single as Map<String, dynamic>;
  final review = member['review'] as Map<String, dynamic>;
  final outputs = (review['outputs'] as List).cast<Map<String, dynamic>>();
  final external = outputs.singleWhere(
    (output) => output['role'] == 'external_payment',
  );
  final amount = external['amount_zat'] as int;
  external['role'] = 'owned_internal';
  review
    ..['external_payment_zat'] = 0
    ..['external_debit_zat'] = review['fee_zat'];
  final roundPool = (content['pools'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((pool) => pool['pool'] == external['pool']);
  roundPool
    ..['external_output_zat'] = 0
    ..['owned_output_zat'] = (roundPool['owned_output_zat'] as int) + amount
    ..['net_zat'] = (int.parse(roundPool['net_zat'] as String) - amount)
        .toString();
  content['presentation'] = {
    'action': 'move',
    'headline_zat': 990000,
    'recipient_count': 0,
  };
  content['total_leaving_zat'] = review['fee_zat'];
  return repeatIndependentRoundMembers(result, count: count);
}

/// Retains an external-payment role while moving its verified amount to zero.
Map<String, dynamic> zeroExternalPaymentRoundMembersForDisplay(
  Map<String, dynamic> source, {
  required int count,
}) {
  final result = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  final content = result['content'] as Map<String, dynamic>;
  final member = (content['members'] as List).single as Map<String, dynamic>;
  final review = member['review'] as Map<String, dynamic>;
  final outputs = (review['outputs'] as List).cast<Map<String, dynamic>>();
  final external = outputs.singleWhere(
    (output) => output['role'] == 'external_payment',
  );
  final retained = outputs.singleWhere(
    (output) => output['role'] == 'owned_internal',
  );
  final amount = external['amount_zat'] as int;
  external['amount_zat'] = 0;
  retained['amount_zat'] = (retained['amount_zat'] as int) + amount;
  review
    ..['external_payment_zat'] = 0
    ..['external_debit_zat'] = review['fee_zat'];

  final roundPool = (content['pools'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((pool) => pool['pool'] == external['pool']);
  roundPool
    ..['external_output_zat'] = 0
    ..['owned_output_zat'] = (roundPool['owned_output_zat'] as int) + amount
    ..['net_zat'] = (int.parse(roundPool['net_zat'] as String) - amount)
        .toString();
  content['presentation'] = {
    'action': 'send',
    'headline_zat': 0,
    'recipient_count': 1,
  };
  content['total_leaving_zat'] = review['fee_zat'];
  return repeatIndependentRoundMembers(result, count: count);
}
