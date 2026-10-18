import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_signing_round_review.dart';
import 'package:seal/data/shared_spend_service.dart';

import 'support/shared_spend_fixture_service.dart';

const _id = 'abababababababababababababababababababababababababababababababab';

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
}
