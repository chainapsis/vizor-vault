import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = 'ab' * 32;
  final handle = 'cd' * 32;
  final review = jsonDecode(
    File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  test(
    'fixture rejects an actual retired hidden acknowledgement call',
    () async {
      final service = RecordingSharedSpendService()..installChannel();
      try {
        await expectLater(
          const MethodChannel('com.keplr.vizor.vault/native')
              .invokeMethod<Object?>('acknowledgeSharedSpendHidden', {
                'version': 1,
                'id': id,
              }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'unimplemented',
            ),
          ),
        );
        expect(
          service.channelCalls.single.method,
          'acknowledgeSharedSpendHidden',
        );
      } finally {
        await service.dispose();
      }
    },
  );

  test(
    'round scan cancellation never calls the retired flat hidden ACK',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      var hiddenFrames = 0;
      final controller = SharedRequestController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: () async {
          hiddenFrames++;
        },
      );
      try {
        await controller.start();
        final operation = controller.operationId!;
        await controller.close();
        expect(service.cancellations, [operation]);
        expect(
          service.channelCalls.map((call) => call.method),
          isNot(contains('acknowledgeSharedSpendHidden')),
        );
        expect(hiddenFrames, 1);
        expect(controller.hasOwner, isFalse);
      } finally {
        controller.dispose();
        await service.dispose();
      }
    },
  );

  test('a selected flat native session is refused before presentation', () {
    expect(
      () => SharedSpendScanSession.fromUnifiedReply({
        'version': 1,
        'id': id,
        'handle': handle,
        'phase': 'scanning',
        'lifetime': {'kind': 'untimed'},
        'stagedFinalCandidate': false,
        'signingRound': false,
      }, id),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_shared_spend_session',
        ),
      ),
    );
  });

  test('flat review event cannot publish a reviewed request', () {
    expect(
      () => SharedSpendEvent.fromNative({
        'version': 1,
        'kind': 'sharedSpend',
        'id': id,
        'phase': 'review',
        'result': {
          'binding': {
            'handle': handle,
            'requestId': review['request_id'],
            'requestDigest': review['request_digest'],
            'accountCommitment': review['account_commitment'],
            'reviewHash': review['review_hash'],
            'effectHash': review['effect_hash'],
            'shieldedSighash': review['shielded_sighash'],
          },
          'review': review,
          'lifetime': {'kind': 'untimed'},
        },
      }),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_shared_spend_event',
        ),
      ),
    );
  });
}
