import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/native_service.dart';
import 'package:haze/data/review.dart';
import 'package:haze/data/review_scan_service.dart';
import 'package:haze/data/signing_response_display.dart';
import 'package:haze/ui/request_controller.dart';

import 'support/mixed_pool_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'a' * 64;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'uses fixed mixed start and approval channels with exact native bindings',
    () async {
      final review = MixedPoolReview.fromNative(mixedPoolReviewFixture());
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'startVaultMixedPoolReviewScan') {
          expect(call.arguments, {'version': 1, 'id': id});
          return {
            'version': 1,
            'id': id,
            'handle': review.handle,
            'profile': MixedPoolReview.profileName,
          };
        }
        expect(call.method, 'approveVaultMixedPoolReview');
        expect(call.arguments, {
          'version': 1,
          'id': id,
          'handle': review.handle,
          'profile': MixedPoolReview.profileName,
          'requestDigest': review.requestDigest,
          'reviewHash': review.reviewHash,
          'effectHash': review.effectHash,
        });
        return {
          'version': 1,
          'id': id,
          'display': Uint8List.fromList(
            utf8.encode(jsonEncode(responseDisplayFields(review))),
          ),
        };
      });
      final service = PlatformReviewScanService();
      final session = await service.start(id, ReviewScanProfile.mixedPoolV1);
      expect(session.profile, ReviewScanProfile.mixedPoolV1);
      final display = await service.approve(id, review);
      expect(calls, [
        'startVaultMixedPoolReviewScan',
        'approveVaultMixedPoolReview',
      ]);
      display.close();
    },
  );

  test(
    'rejects mixed response presentation with a substituted profile or binding',
    () {
      final review = MixedPoolReview.fromNative(mixedPoolReviewFixture());
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (value) => value.remove('profile'),
        (value) => value['profile'] = 'ordinary_v1',
        (value) => value['accountCommitment'] = 'f' * 64,
        (value) => value['requestDigest'] = 'f' * 64,
        (value) => value['reviewHash'] = 'f' * 64,
        (value) => value['effectHash'] = 'f' * 64,
        (value) => value['extra'] = true,
      ]) {
        final fields = responseDisplayFields(review);
        mutate(fields);
        final value = {
          'version': 1,
          'id': id,
          'display': Uint8List.fromList(utf8.encode(jsonEncode(fields))),
        };
        expect(
          () => SigningResponseDisplay.fromReply(value, id: id, review: review),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test(
    'ordinary and mixed native reviews cannot cross the selected profile',
    () async {
      for (final profile in [
        ReviewScanProfile.ordinary,
        ReviewScanProfile.mixedPoolV1,
      ]) {
        final service = RecordingReviewScanService();
        final controller = RequestController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: () async {},
        );
        controller.selectProfile(profile);
        await controller.start();
        final operationId = controller.operationId!;
        final handle = controller.scanHandle!;
        controller.acceptCameraResult(
          operationId,
          handle,
          profile == ReviewScanProfile.ordinary
              ? mixedPoolReviewFixture(handle)
              : requestReviewFixture(handle),
        );
        await controller.close();
        expect(controller.review, isNull);
        expect(controller.canApprove, isFalse);
        expect(service.cancellations, [operationId]);
        controller.dispose();
        await service.privacy.close();
      }
    },
  );

  test(
    'true background hides and retires mixed review without reviving approval',
    () async {
      final service = RecordingReviewScanService();
      final controller = RequestController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: () async {},
      );
      controller.selectProfile(ReviewScanProfile.mixedPoolV1);
      await controller.start();
      final operationId = controller.operationId!;
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(
        operationId,
        handle,
        mixedPoolReviewFixture(handle),
      );
      expect(controller.canApprove, isTrue);
      controller.onLifecycle(AppLifecycleState.paused);
      expect(controller.covered, isTrue);
      expect(controller.review, isNull);
      expect(controller.canApprove, isFalse);
      await controller.close();
      controller.onLifecycle(AppLifecycleState.resumed);
      expect(controller.hasOwner, isFalse);
      expect(controller.canApprove, isFalse);
      controller.approve();
      expect(service.approvals, isEmpty);
      expect(service.cancellations, [operationId]);
      expect(service.acknowledgements, [operationId]);
      controller.dispose();
      await service.privacy.close();
    },
  );
}
