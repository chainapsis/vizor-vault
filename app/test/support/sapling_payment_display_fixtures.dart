import 'dart:convert';

import 'payment_round_test_fixtures.dart';
import 'synthetic_round_amounts.dart';

Map<String, dynamic> publicSaplingPaymentReview(String destination) =>
    jsonDecode(jsonEncode(currentPaymentRound('payments/$destination.json')))
        as Map<String, dynamic>;

Map<String, dynamic> _content(Map<String, dynamic> round) =>
    round['content'] as Map<String, dynamic>;

List<Map<String, dynamic>> _members(Map<String, dynamic> round) =>
    (_content(round)['members'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic> _review(Map<String, dynamic> member) =>
    member['review'] as Map<String, dynamic>;

List<Map<String, dynamic>> _outputs(Map<String, dynamic> review) =>
    (review['outputs'] as List).cast<Map<String, dynamic>>();

/// Composes public native DTOs to exercise collection screens. The resulting
/// fixture represents display facts only and does not establish PCZT admission.
Map<String, dynamic> saplingCollectionForDisplay({required bool batch}) {
  final round = publicSaplingPaymentReview('external-ironwood');
  final members = _members(round).toList();
  if (batch) {
    final second = _members(publicSaplingPaymentReview('owned-transparent'))
        .single;
    members.add(second..['ordinal'] = 1);
  } else {
    final review = _review(members.single);
    _outputs(review)
            .singleWhere((output) => output['amount_zat'] != 0)['amount_zat'] =
        1070000;
    for (final (index, destination, value) in const [
      (0, 'transparent', 400000),
      (1, 'transparent-script-hash', 500000),
    ]) {
      final original = _review(
        _members(publicSaplingPaymentReview(destination)).single,
      );
      final output = _outputs(original)
          .singleWhere((output) => output['amount_zat'] != 0);
      _outputs(review)
          .add({...output, 'action_index': index, 'amount_zat': value});
    }
    (review['action_counts'] as List).singleWhere(
      (count) => count['pool'] == 'transparent',
    )['actions'] = 2;
    review['resource_usage']['total_actions'] = 6;
    review
      ..['fee_zat'] = 30000
      ..['conventional_fee_zat'] = 30000
      ..['external_payment_zat'] = 1970000
      ..['external_debit_zat'] = 2000000;
    for (final balance in review['pool_balances'] as List) {
      final outputZat = switch (balance['pool']) {
        'ironwood' => 1070000,
        'transparent' => 900000,
        _ => 0,
      };
      balance['output_zat'] = outputZat;
      balance['net_zat'] = (balance['input_zat'] as int) - outputZat;
    }
  }

  return _collection(round, members);
}

/// Combines two independent public projections without changing their outputs.
Map<String, dynamic> mixedBatchForDisplay(
  Map<String, dynamic> first,
  Map<String, dynamic> second,
) {
  final round = jsonDecode(jsonEncode(first)) as Map<String, dynamic>;
  final next =
      jsonDecode(jsonEncode(_members(second).single)) as Map<String, dynamic>;
  return _collection(round, [_members(round).single, next..['ordinal'] = 1]);
}

Map<String, dynamic> _collection(
  Map<String, dynamic> round,
  List<Map<String, dynamic>> members,
) {
  final content = _content(round);
  for (final pool in (content['pools'] as List).cast<Map<String, dynamic>>()) {
    final name = pool['pool'];
    var input = 0;
    var owned = 0;
    var external = 0;
    for (final member in members) {
      final review = _review(member);
      final balance = (review['pool_balances'] as List).singleWhere(
        (balance) => balance['pool'] == name,
      );
      input += balance['input_zat'] as int;
      for (final output in _outputs(
        review,
      ).where((output) => output['pool'] == name)) {
        final value = output['amount_zat'] as int;
        if (output['role'] == 'external_payment') {
          external += value;
        } else {
          owned += value;
        }
      }
    }
    pool
      ..['input_zat'] = input
      ..['owned_output_zat'] = owned
      ..['external_output_zat'] = external
      ..['net_zat'] = '${input - owned}';
  }
  final recipients = members
      .expand((m) => _outputs(_review(m)))
      .where((o) => o['role'] == 'external_payment' && o['amount_zat'] != 0);
  content['presentation'] = {
    'action': 'send',
    'headline_zat': recipients.fold<int>(
      0,
      (sum, o) => sum + (o['amount_zat'] as int),
    ),
    'recipient_count': recipients.length,
  };
  round['member_count'] = members.length;
  content
    ..['members'] = members
    ..['fee_zat'] = members.fold<int>(
      0,
      (total, member) => total + (_review(member)['fee_zat'] as int),
    )
    ..['total_leaving_zat'] = members.fold<int>(
      0,
      (total, member) => total + (_review(member)['external_debit_zat'] as int),
    );
  return withSyntheticRoundAmounts(round);
}
