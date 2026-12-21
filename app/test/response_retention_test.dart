import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/response_retention.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

const _firstOwnerId =
    'abababababababababababababababababababababababababababababababab';
const _replacementOwnerId =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
const _successorHandle =
    'c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  group('ResponseRetention transitions', () {
    late SharedRoundReviewReady review;
    late SharedRoundReviewReady successorReview;

    setUp(() {
      final service = RecordingSharedSpendService(canonicalRound: true);
      review = SharedRoundReviewReady.fromNativeReply(
        service.adoptedReviewReply(_firstOwnerId),
        _firstOwnerId,
      );
      successorReview = SharedRoundReviewReady.fromNativeReply(
        service.adoptedReviewReply(_replacementOwnerId),
        _replacementOwnerId,
      );
    });

    test('only a retained response holds a review to redisplay', () {
      const none = NoRetention();
      const owner = RetainedOwner();
      final response = RetainedRoundResponse(review);

      expect(none.holdsOwner, isFalse);
      expect(none.redisplayReview, isNull);
      expect(owner.holdsOwner, isTrue);
      expect(owner.redisplayReview, isNull);
      expect(response.holdsOwner, isTrue);
      expect(response.redisplayReview, same(review));
    });

    test('publication retains the response with its own review', () {
      for (final from in <ResponseRetention>[
        const NoRetention(),
        const RetainedOwner(),
        RetainedRoundResponse(review),
      ]) {
        final next = from.published(successorReview);
        expect(next, isA<RetainedRoundResponse>(), reason: '$from');
        expect(next.redisplayReview, same(successorReview), reason: '$from');
      }
    });

    test('an admitted review detaches the response but keeps the owner', () {
      expect(const NoRetention().reviewAdmitted(), isA<NoRetention>());
      expect(const RetainedOwner().reviewAdmitted(), isA<RetainedOwner>());
      final replaced = RetainedRoundResponse(review).reviewAdmitted();
      expect(replaced, isA<RetainedOwner>());
      expect(replaced.redisplayReview, isNull);
    });

    test('native retention keeps what was retained and adds the owner', () {
      expect(const NoRetention().retainedByNative(), isA<RetainedOwner>());
      expect(const RetainedOwner().retainedByNative(), isA<RetainedOwner>());
      final kept = RetainedRoundResponse(review).retainedByNative();
      expect(kept, isA<RetainedRoundResponse>());
      expect(kept.redisplayReview, same(review));
    });

    test('a retained owner can only regain a response by publication', () {
      ResponseRetention state = const RetainedOwner();
      state = state.retainedByNative().reviewAdmitted().retainedByNative();
      expect(state.redisplayReview, isNull);
      expect(state.published(review).redisplayReview, same(review));
    });
  });

  group('SharedRequestController retention', () {
    late RecordingSharedSpendService service;
    late SharedRequestController controller;

    setUp(() {
      service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: _AllowedCamera(),
      );
    });

    tearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    Future<SharedRoundReviewReady> publishAndHide() async {
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await _flush();
      final published = controller.review! as SharedRoundReviewReady;
      await controller.approve();
      expect(controller.phase, RequestPhase.responded);
      await controller.hideResponse();
      expect(controller.hasRetainedResponse, isTrue);
      return published;
    }

    Future<String> admitReplacement() async {
      final previousId = controller.operationId!;
      service.transformReply = (method, value) => switch (method) {
        'startSigningScan' => {
          ...value as Map,
          'replacementCandidate': true,
          'handle': _successorHandle,
        },
        'acknowledgeSigningScanHidden' => {
          ...service.adoptedReviewReply(_replacementOwnerId),
          'id': previousId,
          'outcome': 'replaced',
        },
        'cancelSharedSpendReview' => {...value as Map, 'retained': true},
        _ => value,
      };
      await controller.start();
      service.emitScanReady(previousId, handle: _successorHandle);
      await _flush();
      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.operationId, _replacementOwnerId);
      return previousId;
    }

    test(
      'redisplay presents the review the response was published with',
      () async {
        final published = await publishAndHide();
        expect(controller.canRedisplayResponse, isTrue);

        await controller.redisplayResponse();

        expect(controller.phase, RequestPhase.responded);
        expect(controller.review, same(published));
        expect(service.redisplays, [controller.operationId]);
        expect(service.redisplays, hasLength(1));
      },
    );

    test('a cancelled successor scan keeps the retained response', () async {
      final published = await publishAndHide();
      service.transformReply = (method, value) => method == 'cancelSigningScan'
          ? {...value as Map, 'retained': true}
          : value;
      await controller.start();
      expect(controller.phase, RequestPhase.scanning);

      await controller.close();

      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasRetainedResponse, isTrue);
      expect(controller.canRedisplayResponse, isTrue);
      await controller.redisplayResponse();
      expect(controller.review, same(published));
    });

    test('a verified replay presents the retained review', () async {
      final published = await publishAndHide();
      final id = controller.operationId!;
      service.transformReply = (method, value) {
        if (method != 'acknowledgeSigningScanHidden') return value;
        return {
          'version': 1,
          'id': id,
          'phase': 'response',
          'outcome': 'replay',
          'ownerId': id,
          'displayId': sharedSpendFixtureDisplayId,
          'frameCount': 2,
          'coarserFrameCounts': <int>[],
          'repairFrameCount': 0,
        };
      };

      await controller.start();
      service.emitScanReady(id);
      await _flush();

      expect(controller.phase, RequestPhase.responded);
      expect(controller.operationId, id);
      expect(controller.review, same(published));
      expect(controller.response!.id, id);
      expect(service.approvals, [id]);
    });

    test('a successor scan released by native drops the response', () async {
      await publishAndHide();
      final id = controller.operationId!;
      await controller.start();
      expect(controller.phase, RequestPhase.scanning);

      await controller.close();

      expect(service.cancelCalls.single.id, id);
      expect(controller.hasOwner, isFalse);
      expect(controller.hasRetainedResponse, isFalse);
      expect(controller.canRedisplayResponse, isFalse);
      await controller.redisplayResponse();
      expect(service.redisplays, isEmpty);
    });

    test('a cancelled first scan retains only the owner', () async {
      service.transformReply = (method, value) => method == 'cancelSigningScan'
          ? {...value as Map, 'retained': true}
          : value;
      await controller.start();
      await controller.close();

      expect(controller.hasOwner, isTrue);
      expect(controller.hasRetainedResponse, isFalse);
      expect(controller.canRedisplayResponse, isFalse);
      await controller.redisplayResponse();
      expect(service.redisplays, isEmpty);
    });

    test(
      'an admitted replacement review detaches the earlier response',
      () async {
        await publishAndHide();
        await admitReplacement();

        expect(controller.hasOwner, isTrue);
        expect(controller.hasRetainedResponse, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
      },
    );

    test(
      'cancelling a replacement review cannot revive the earlier response',
      () async {
        await publishAndHide();
        await admitReplacement();

        await controller.close();

        expect(service.cancelledReviews.single.id, _replacementOwnerId);
        expect(controller.phase, RequestPhase.idle);
        expect(controller.hasOwner, isTrue);
        expect(controller.operationId, _replacementOwnerId);
        expect(controller.hasRetainedResponse, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
        await controller.redisplayResponse();
        expect(service.redisplays, isEmpty);
      },
    );

    for (final lateOwner in ['earlier', 'replacement']) {
      test(
        'a late $lateOwner response replay after replacement fails closed',
        () async {
          await publishAndHide();
          final previousId = await admitReplacement();
          await controller.close();
          final currentId = controller.operationId!;
          service.transformReply = (method, value) {
            if (method != 'acknowledgeSigningScanHidden') return value;
            return {
              'version': 1,
              'id': currentId,
              'phase': 'response',
              'outcome': 'replay',
              'ownerId': lateOwner == 'earlier' ? previousId : currentId,
              'displayId': sharedSpendFixtureDisplayId,
              'frameCount': 2,
              'coarserFrameCounts': <int>[],
              'repairFrameCount': 0,
            };
          };

          await controller.start();
          service.emitScanReady(currentId);
          await _flush();

          expect(controller.phase, isNot(RequestPhase.responded));
          expect(controller.response, isNull);
          expect(controller.hasRetainedResponse, isFalse);
          expect(controller.canRedisplayResponse, isFalse);
          expect(service.redisplays, isEmpty);
          expect(service.frameRequests, isEmpty);
        },
      );
    }

    test('a published replacement replaces the retained review', () async {
      final first = await publishAndHide();
      await admitReplacement();
      final replacement = controller.review! as SharedRoundReviewReady;
      expect(replacement, isNot(same(first)));

      await controller.approve();
      await controller.hideResponse();
      await controller.redisplayResponse();

      expect(controller.phase, RequestPhase.responded);
      expect(controller.review, same(replacement));
      expect(service.redisplays, [_replacementOwnerId]);
    });

    for (final exit in ['done', 'background', 'revoked']) {
      test('no redisplay after exit: $exit', () async {
        await publishAndHide();
        final id = controller.operationId!;

        switch (exit) {
          case 'done':
            await controller.redisplayResponse();
            await controller.finishResponsePresentation(
              completedNormally: true,
            );
            service.redisplays.clear();
          case 'background':
            controller.onLifecycle(AppLifecycleState.paused);
            await _flush();
            controller.onLifecycle(AppLifecycleState.resumed);
          case 'revoked':
            service.emitRevoked(id);
        }
        await _flush();

        expect(service.terminated, [id]);
        expect(controller.hasOwner, isFalse);
        expect(controller.hasRetainedResponse, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
        await controller.redisplayResponse();
        expect(service.redisplays, isEmpty);
        expect(controller.response, isNull);
      });
    }
  });
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}
