import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_signing_round_review.dart';
import 'package:seal/data/shared_spend_service.dart';
import 'package:seal/data/spend_review.dart';

import 'support/shared_spend_fixture_service.dart';

const _id = 'abababababababababababababababababababababababababababababababab';

// Exact second-round review emitted by the native C ABI transparent continuation
// host test. The UTF-8 fixture is 3,122 bytes and has SHA-256
// 7fa96f2e54d74899483bb9ca95ae97931eb8208672b95051cd3f09cac7f88779.
final String _ownedTransparentReviewSource = File(
  'test/fixtures/signing_round_owned_transparent_review.json',
).readAsStringSync();

Map<String, dynamic> _ownedTransparentReview() =>
    jsonDecode(_ownedTransparentReviewSource) as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'decodes the strict canonical round review and aggregate facts',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      addTearDown(service.dispose);

      final outcome = await service.acknowledgeRoundScanHidden(
        _id,
        sharedSpendFixtureHandle,
      );

      expect(outcome, isA<SharedRoundReviewed>());
      final review = (outcome as SharedRoundReviewed).ready.review;
      expect(review.operationId, _id);
      expect(review.members, hasLength(1));
      expect(review.members.single.review.review.schemaVersion, 3);
      expect(review.members.single.review.review.transparentInputs, isEmpty);
      expect(review.externalOutgoingZat, 200000);
      expect(review.feeZat, 10000);
      expect(review.totalLeavingZat, 210000);
      expect(review.projectedResponseFragments, 2);
    },
  );

  test(
    'uses only opaque app identifiers in the hidden acknowledgement',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      addTearDown(service.dispose);

      await service.acknowledgeRoundScanHidden(_id, sharedSpendFixtureHandle);

      final call = service.channelCalls.single;
      expect(call.method, 'acknowledgeSigningScanHidden');
      expect(call.arguments, {
        'version': 1,
        'id': _id,
        'handle': sharedSpendFixtureHandle,
      });
    },
  );

  test('rejects aggregate drift and unknown wrapper fields', () async {
    final service = RecordingSharedSpendService();
    addTearDown(service.dispose);
    final review = service.roundReview(_id);

    expect(
      () => NativeSigningRoundReview.fromNative({
        ...review,
        'fee_zat': 10001,
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...review,
        'native_handle': '00' * 32,
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
  });

  test('decodes the canonical owned-transparent continuation review', () {
    expect(utf8.encode(_ownedTransparentReviewSource), hasLength(3122));
    final review = _ownedTransparentReview();

    final parsed = NativeSigningRoundReview.fromNative(
      review,
      expectedBinding: review['review_binding'] as String,
    );

    expect(parsed.roundIndex, 1);
    expect(parsed.members.single.review.review.transparentInputs, hasLength(1));
    final payment = parsed.members.single.review.review.payments.single;
    expect(payment.pool, SpendPool.transparent);
    expect(payment.addressKind, SpendAddressKind.tex);
    expect(payment.receiverKind, SpendReceiverKind.transparent);
    expect(payment.amountZat, 75000);
    expect(parsed.externalOutgoingZat, 75000);
    expect(parsed.feeZat, 10000);
    expect(parsed.totalLeavingZat, 85000);
  });
}
