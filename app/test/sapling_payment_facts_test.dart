import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

Map<String, dynamic> fixture() => jsonDecode(
  File('../fixtures/app/sapling-self-only-native-review.json')
      .readAsStringSync(),
) as Map<String, dynamic>;
Map<String, dynamic> member(Map<String, dynamic> value) =>
    value['content']['members'][0]['review'] as Map<String, dynamic>;
NativeSigningRoundReview decode(Map<String, dynamic> value) =>
    NativeSigningRoundReview.fromNative(
      value,
      expectedBinding:
          '9db9ad8a84b7d6d8237e5707ad030ea9ca74e60a79f96992b7c9bf4f825f08d9',
    );

// Parser-only variants of public fixtures. Real producer request,
// signature and proof binding is tested by the Rust host, not these mutations.
Map<String, dynamic> paymentFixture(String pool) {
  final value = fixture();
  final review = member(value);
  final positive = (review['outputs'] as List).cast<Map>().singleWhere(
    (o) => o['amount_zat'] > 0,
  );
  final content = value['content'] as Map;
  final pools = (content['pools'] as List).cast<Map>();
  if (pool == 'ironwood') {
    final ordinary = jsonDecode(
      File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
    );
    final external = (ordinary['outputs'] as List).cast<Map>().firstWhere(
      (o) => o['role'] == 'external_payment',
    );
    positive['role'] = 'external_payment';
    positive['address'] = external['address'];
    positive['receiver_hex'] = external['receiver_hex'];
    review['external_payment_zat'] = positive['amount_zat'];
    review['external_debit_zat'] = positive['amount_zat'] + review['fee_zat'];
    final aggregate = pools.singleWhere((p) => p['pool'] == 'ironwood');
    aggregate['owned_output_zat'] = 0;
    aggregate['external_output_zat'] = positive['amount_zat'];
    aggregate['net_zat'] = '0';
  } else {
    positive['amount_zat'] = 1974999;
    (review['outputs'] as List).add({
      ...positive,
      'pool': 'transparent',
      'action_index': 0,
      'role': 'external_payment',
      'address_kind': 'transparent',
      'receiver_kind': 'transparent',
      'address': 'tmY8sXpoQXz7XgZBjdXDuy53yYGM2GhXLfV',
      'receiver_hex': '76a914f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f5f588ac',
      'amount_zat': 1,
      'memo_hex': null,
      'memo_kind': 'none',
    });
    (review['action_counts'] as List).cast<Map>().singleWhere(
      (p) => p['pool'] == 'transparent',
    )['actions'] = 1;
    review['resource_usage']['total_actions'] = 5;
    review['fee_zat'] = 25000;
    review['conventional_fee_zat'] = 25000;
    review['external_payment_zat'] = 1;
    review['external_debit_zat'] = 25001;
    content['fee_zat'] = 25000;
    for (final p in (review['pool_balances'] as List).cast<Map>()) {
      if (p['pool'] == 'ironwood') {
        p['output_zat'] = 1974999;
        p['net_zat'] = -1974999;
      }
      if (p['pool'] == 'transparent') {
        p['output_zat'] = 1;
        p['net_zat'] = -1;
      }
    }
    final ironwood = pools.singleWhere((p) => p['pool'] == 'ironwood');
    ironwood['owned_output_zat'] = 1974999;
    ironwood['net_zat'] = '-1974999';
    final transparent = pools.singleWhere((p) => p['pool'] == 'transparent');
    transparent['external_output_zat'] = 1;
    transparent['net_zat'] = '0';
  }
  content['total_leaving_zat'] = review['external_debit_zat'];
  return value;
}

void main() {
  for (final pool in ['ironwood', 'transparent']) {
    test('Sapling $pool payment keeps verified destination facts', () {
      final round = decode(paymentFixture(pool));
      final review = round.members.single.review.review;
      final output = review.paymentDestinations.single;
      expect(review.hasSaplingSpends, isTrue);
      expect(review.isSelfOnlySaplingMove, isFalse);
      expect(output.role, SpendOutputRole.externalPayment);
      expect(output.amountZat, greaterThan(0));
      expect(
        output.pool,
        pool == 'ironwood' ? SpendPool.ironwood : SpendPool.transparent,
      );
      expect(
        output.addressKind,
        pool == 'ironwood'
            ? SpendAddressKind.unified
            : SpendAddressKind.transparent,
      );
      expect(
        output.receiverKind,
        pool == 'ironwood'
            ? SpendReceiverKind.orchard
            : SpendReceiverKind.transparent,
      );
      expect(
        review.externalDebitZat,
        review.externalPaymentZat + review.feeZat,
      );
      if (pool == 'transparent') expect(output.memo, isNull);
    });
  }
  test(
    'owned transparent destination remains a public pool, not shielded change',
    () {
      final value = paymentFixture('transparent');
      final review = member(value);
      final output = (review['outputs'] as List).cast<Map>().singleWhere(
        (o) => o['pool'] == 'transparent',
      );
      output['role'] = 'owned_external_payment';
      review['external_payment_zat'] = 1;
      review['external_debit_zat'] = review['fee_zat'];
      final content = value['content'] as Map;
      content['total_leaving_zat'] = review['fee_zat'];
      final pool = (content['pools'] as List).cast<Map>().singleWhere(
        (p) => p['pool'] == 'transparent',
      );
      pool['owned_output_zat'] = 1;
      pool['external_output_zat'] = 0;
      pool['net_zat'] = '-1';
      final parsed = decode(value).members.single.review.review;
      final destination = parsed.paymentDestinations.single;
      expect(destination.role, SpendOutputRole.ownedExternalPayment);
      expect(destination.pool, SpendPool.transparent);
      expect(destination.addressKind, SpendAddressKind.transparent);
      expect(destination.receiverKind, SpendReceiverKind.transparent);
      expect(parsed.isSelfOnlySaplingMove, isTrue);
      expect(parsed.externalPaymentZat, 1);
      expect(parsed.externalDebitZat, parsed.feeZat);
    },
  );
}
