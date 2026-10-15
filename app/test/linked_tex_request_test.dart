import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/native_service.dart';
import 'package:haze/data/review.dart';
import 'package:haze/data/review_scan_service.dart';
import 'package:haze/data/signing_response_display.dart';
import 'package:haze/ui/request_controller.dart';

import 'support/linked_tex_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'a' * 64;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('uses dedicated linked scan and approval channels without ordinary or batch bindings', () async {
    final review = LinkedTexReview.fromNative(linkedTexReviewFixture());
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'startVaultLinkedTexReviewScan') {
        expect(call.arguments, {'version': 1, 'id': id});
        return {
          'version': 1,
          'id': id,
          'handle': review.handle,
          'profile': LinkedTexReview.profileName,
        };
      }
      expect(call.method, 'approveVaultLinkedTexReview');
      expect(call.arguments, {
        'version': 1,
        'id': id,
        'handle': review.handle,
        'profile': LinkedTexReview.profileName,
        'linkedDigest': review.linkedDigest,
        'reviewHash': review.reviewHash,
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
    final session = await service.start(id, ReviewScanProfile.linkedTexV1);
    expect(session.profile, ReviewScanProfile.linkedTexV1);
    final display = await service.approve(id, review);
    expect(calls, [
      'startVaultLinkedTexReviewScan',
      'approveVaultLinkedTexReview',
    ]);
    display.close();
    expect(display.frames.first.isDark(0, 0), isFalse);
  });

  test('rejects crossed or partial linked response metadata before publishing QR modules', () {
    final review = LinkedTexReview.fromNative(linkedTexReviewFixture());
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (value) => value['profile'] = 'independent_transaction_batch_v1',
      (value) => value['kind'] = 'signingResponse',
      (value) => value['accountCommitment'] = 'e' * 64,
      (value) => value['linkedDigest'] = 'e' * 64,
      (value) => value['reviewHash'] = 'e' * 64,
      (value) => value['texContextCommitment'] = 'E' * 64,
      (value) => value['requestId'] = 'a' * 63,
      (value) => value['effectHash'] = 'e' * 64,
      (value) => value['batchDigest'] = 'e' * 64,
      (value) => value.remove('texContextCommitment'),
      (value) => value['frames'] = [],
    ]) {
      final fields = responseDisplayFields(review);
      mutate(fields);
      expect(
        () => SigningResponseDisplay.fromReply(
          {
            'version': 1,
            'id': id,
            'display': Uint8List.fromList(utf8.encode(jsonEncode(fields))),
          },
          id: id,
          review: review,
        ),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('ordinary and linked reviews cannot cross their explicitly selected profile', () async {
    for (final profile in [
      ReviewScanProfile.ordinary,
      ReviewScanProfile.linkedTexV1,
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
            ? linkedTexReviewFixture(handle)
            : requestReviewFixture(handle),
      );
      await controller.close();
      expect(controller.review, isNull);
      expect(controller.canApprove, isFalse);
      expect(service.approvals, isEmpty);
      expect(service.cancellations, [operationId]);
      controller.dispose();
      await service.privacy.close();
    }
  });

  test(
    'background revokes the complete pair without restoring a partial approval',
    () async {
      final service = RecordingReviewScanService();
      final controller = RequestController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: () async {},
      );
      controller.selectProfile(ReviewScanProfile.linkedTexV1);
      await controller.start();
      final operationId = controller.operationId!;
      controller.acceptCameraResult(
        operationId,
        controller.scanHandle!,
        linkedTexReviewFixture(controller.scanHandle),
      );
      expect(controller.canApprove, isTrue);
      controller.onLifecycle(AppLifecycleState.paused);
      expect(controller.covered, isTrue);
      expect(controller.review, isNull);
      expect(controller.canApprove, isFalse);
      await controller.close();
      controller.onLifecycle(AppLifecycleState.resumed);
      controller.approve();
      expect(controller.hasOwner, isFalse);
      expect(service.approvals, isEmpty);
      expect(service.cancellations, [operationId]);
      expect(service.acknowledgements, [operationId]);
      controller.dispose();
      await service.privacy.close();
    },
  );
}
