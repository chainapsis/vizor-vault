import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

import 'support/design_capture.dart';
import 'support/independent_native_review_fixtures.dart';

import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/product_review_harness.dart';

import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';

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

// Mutations exercise the parser only; the pinned producer capture stays intact.
Map<String, dynamic> syntheticFixture(IndependentNativeReviewFixture capture) {
  decode(capture.review, expectedBinding: capture.binding);
  capture.verifyUnchanged();
  return jsonDecode(capture.source) as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'self-only Sapling review shows the real destination, not zero padding',
    (tester) async {
      final capture = fixture();
      addTearDown(capture.verifyUnchanged);
      final round = decode(capture.review, expectedBinding: capture.binding);
      final review = round.members.single.review.review;
      final destination = review.outputs.singleWhere((o) => o.amountZat > 0);
      final padding = review.outputs
          .where((o) => o.amountZat == 0)
          .map((o) => o.address)
          .toSet();
      await pumpProductReview(tester, capture.review);
      Finder address(String value) => find.byWidgetPredicate(
        (w) =>
            (w is VaultChunkedValue && w.value == value) ||
            (w is AddressBlock && w.address == value),
      );
      for (final value in {...padding, destination.address}) {
        expect(address(value), findsNothing);
      }
      expect(
        tester.widget<AmountHero>(find.byType(AmountHero)).amount,
        formatReviewZecAmount(1980000),
      );
      await openProductReviewDetails(tester);
      expect(address(destination.address), findsWidgets);
      expect(review.outputs.where((o) => o.amountZat == 0), isNotEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  test('native projection is the unchanged Rust-produced public fixture', () {
    final capture = fixture();
    decode(capture.review, expectedBinding: capture.binding);
    addTearDown(capture.verifyUnchanged);
    const path = '../fixtures/app/sapling-self-only-native-review.json';
    final provenance = jsonDecode(
      File('../fixtures/app/sapling-self-only-native-review.provenance.json')
          .readAsStringSync(),
    );
    expect(provenance['publicSyntheticOnly'], isTrue);
    expect(provenance['factsEdited'], isFalse);
    final hash = Process.runSync('python3', [
      '-c',
      'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())',
      path,
    ]);
    expect(hash.exitCode, 0);
    expect(
      (hash.stdout as String).trim(),
      '12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca',
    );
    expect(
      provenance['sha256'],
      '12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca',
    );
    expect(File(path).lengthSync(), provenance['bytes']);
    final source = File(path).readAsStringSync();
    final historical = jsonDecode(source) as Map<String, dynamic>;
    expect(historical['schema_version'], 2);
    expect(
      () => decode(
        historical,
        expectedBinding: historical['review_binding'] as String,
      ),
      throwsFormatException,
    );
    expect(File(path).readAsStringSync(), source);
  });
  test('actual native Sapling review preserves both scopes and self migration facts', () {
    final capture = fixture();
    addTearDown(capture.verifyUnchanged);
    final value = decode(capture.review, expectedBinding: capture.binding);
    expect(value.operationId, capture.ownerId);
    expect(value.reviewBinding, capture.binding);
    expect(value.requestDigest, capture.review['request_digest']);
    expect(value.network, SpendNetwork.testnet);
    expect(value.members.single.ordinal, 0);
    expect(value.pools.map((p) => p.pool), [
      SpendPool.transparent,
      SpendPool.sapling,
      SpendPool.orchard,
      SpendPool.ironwood,
    ]);
    expect(value.feeZat, 20000);
    expect(value.totalLeavingZat, 20000);
    expect(value.allMembersInternalMove, isTrue);
    expect(value.internalOutputZat, 1980000);
    final review = value.members.single.review.review;
    expect(review.inputs.where((i) => i.pool == SpendPool.sapling).length, 2);
    expect(review.requiredSignatures.map((s) => s.pool), [
      SpendSignaturePool.sapling,
      SpendSignaturePool.sapling,
    ]);
    expect(
      review.outputs.every((o) => o.role != SpendOutputRole.externalPayment),
      isTrue,
    );
    expect(
      review.outputs
          .where((o) => o.pool == SpendPool.ironwood)
          .fold<int>(0, (sum, o) => sum + o.amountZat),
      1980000,
    );
  });

  test(
    'Sapling pool summary decodes supplied rows and refuses malformed pools',
    () {
      final capture = fixture();
      addTearDown(capture.verifyUnchanged);
      // Rust's producer_row_13_payment_sapling_positive_pool_set owns
      // completeness of the aggregate pool set. Dart decodes the supplied rows.
      final absent = syntheticFixture(capture);
      final pools = absent['content']['pools'] as List;
      expect(pools.where((pool) => pool['pool'] == 'sapling'), hasLength(1));
      pools.removeWhere((pool) => pool['pool'] == 'sapling');
      final projected = decode(absent, expectedBinding: capture.binding);
      expect(projected.pools.map((row) => row.pool), [
        SpendPool.transparent,
        SpendPool.orchard,
        SpendPool.ironwood,
      ]);
      expect(projected.members.single.review.review.hasSaplingSpends, isTrue);

      for (final invalid in ['orchard', 'unknown']) {
        final malformed = syntheticFixture(capture);
        (malformed['content']['pools'] as List).singleWhere(
          (pool) => pool['pool'] == 'sapling',
        )['pool'] = invalid;
        expect(
          () => decode(malformed, expectedBinding: capture.binding),
          throwsFormatException,
          reason: invalid,
        );
      }
    },
  );
}
