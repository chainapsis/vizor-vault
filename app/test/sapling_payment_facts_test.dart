import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/independent_native_review_fixtures.dart';

IndependentNativeReviewFixture fixture() =>
    independentNativeReview('sapling-self.json');
Map<String, dynamic> member(Map<String, dynamic> value) =>
    value['content']['members'][0]['review'] as Map<String, dynamic>;
NativeSigningRoundReview decode(
  Map<String, dynamic> value, {
  required String expectedBinding,
}) => NativeSigningRoundReview.fromNative(
  value,
  expectedBinding: expectedBinding,
);

// Parser-only variants of public fixtures. Real producer request,
// signature and proof binding is tested by the Rust host, not these mutations.
Map<String, dynamic> paymentFixture(
  String pool,
  IndependentNativeReviewFixture capture,
) {
  final parent = decode(capture.review, expectedBinding: capture.binding);
  expect(parent.operationId, capture.ownerId);
  expect(parent.reviewBinding, capture.binding);
  expect(parent.requestDigest, capture.review['request_digest']);
  expect(parent.network, SpendNetwork.testnet);
  expect(parent.members.single.ordinal, 0);
  capture.verifyUnchanged();
  final value = jsonDecode(capture.source) as Map<String, dynamic>;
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
  test(
    'historical Sapling accounting fixture keeps provenance and is refused',
    () {
      final capture = fixture();
      decode(capture.review, expectedBinding: capture.binding);
      addTearDown(capture.verifyUnchanged);
      const path = '../fixtures/app/sapling-self-only-native-review.json';
      final file = File(path);
      final source = file.readAsStringSync();
      final provenance = jsonDecode(
        File('../fixtures/app/sapling-self-only-native-review.provenance.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final checksum = Process.runSync('python3', [
        '-c',
        'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
        path,
      ]);
      const expected =
          '12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca';
      expect(checksum.exitCode, 0);
      expect((checksum.stdout as String).trim(), expected);
      expect(provenance['sha256'], expected);
      expect(provenance['bytes'], file.lengthSync());
      expect(provenance['publicSyntheticOnly'], isTrue);
      expect(provenance['factsEdited'], isFalse);
      final historical = jsonDecode(source) as Map<String, dynamic>;
      expect(historical['schema_version'], 2);
      expect(
        () => decode(
          historical,
          expectedBinding: historical['review_binding'] as String,
        ),
        throwsFormatException,
      );
      expect(file.readAsStringSync(), source);
    },
  );

  for (final pool in ['ironwood', 'transparent']) {
    test(
      'synthetic Sapling $pool payment keeps verified destination facts',
      () {
        final capture = fixture();
        addTearDown(capture.verifyUnchanged);
        final round = decode(
          paymentFixture(pool, capture),
          expectedBinding: capture.binding,
        );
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
      },
    );
  }
  test(
    'synthetic owned transparent destination stays public, not shielded change',
    () {
      final capture = fixture();
      addTearDown(capture.verifyUnchanged);
      final external = paymentFixture('transparent', capture);
      decode(external, expectedBinding: capture.binding);
      final value = jsonDecode(jsonEncode(external)) as Map<String, dynamic>;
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
      final parsed = decode(
        value,
        expectedBinding: capture.binding,
      ).members.single.review.review;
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
