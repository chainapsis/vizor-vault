import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:vault/ui/shared_request_controller.dart';

import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

final class _HeldReply {
  _HeldReply(this.outcome);
  final SharedRoundScanOutcome? outcome;
  final release = Completer<void>();
}

/// Hold the decoded native result, not a synthesized event or a second RPC.
final class _HeldRoundService implements SharedSpendService {
  _HeldRoundService(this.native);
  final RecordingSharedSpendService native;
  final replies = <_HeldReply>[];

  @override
  Future<SharedRoundScanOutcome?> acknowledgeRoundScanHidden(
    String id,
    String handle,
  ) async {
    final reply = _HeldReply(
      await native.acknowledgeRoundScanHidden(id, handle),
    );
    replies.add(reply);
    await reply.release.future;
    return reply.outcome;
  }

  @override
  Stream<SharedSpendEvent> get events => native.events;
  @override
  Future<SharedSpendScanSession> start(String id) => native.start(id);
  @override
  void prepareAdoptedSession(SharedSpendScanSession session) =>
      native.prepareAdoptedSession(session);
  @override
  Future<SharedSpendResponse> finish(String id, SharedRequestBinding binding) =>
      native.finish(id, binding);
  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) => native.responseFrame(id, response, index);
  @override
  Future<void> cancel(String id, {String? handle}) =>
      native.cancel(id, handle: handle);
  @override
  Future<void> concealResponse(String id, String displayId) =>
      native.concealResponse(id, displayId);
  @override
  Future<SharedSpendResponse> redisplayResponse(
    String id, {
    required bool signingRound,
  }) => native.redisplayResponse(id, signingRound: signingRound);
  @override
  Future<bool> cancelReview(String id, SharedRoundBinding binding) =>
      native.cancelReview(id, binding);
  @override
  Future<void> terminate(String id) => native.terminate(id);

  // Before retirement, main also uses this shared method for round cleanup.
  // Forward it there so this regression can travel without the retirement.
  Future<void> acknowledgeHidden(String id, {String? displayId}) async {
    await (native as dynamic).acknowledgeHidden(id, displayId: displayId);
  }
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

final class _Rig {
  _Rig({bool timed = false, bool replays = false}) {
    native = RecordingSharedSpendService(
      canonicalRound: true,
      autoClose: timed,
      replayAfterFirstReview: replays,
      roundReviewBuilder: (id) => {
        ...native.defaultRoundReview(id),
        'roundCount': 3,
        'final_round': false,
      },
    )..installChannel();
    service = _HeldRoundService(native);
    controller = SharedRequestController(
      service,
      camera: _AllowedCamera(),
      waitForHiddenFrame: () async {},
      now: () => now,
    );
  }

  late final RecordingSharedSpendService native;
  late final _HeldRoundService service;
  late final SharedRequestController controller;
  Duration now = Duration.zero;
  bool _controllerDisposed = false;

  Future<_HeldReply> scan() async {
    final count = service.replies.length;
    await controller.start();
    expect(controller.phase, RequestPhase.scanning);
    native.emitScanReady(controller.operationId!, remainingMs: 120000);
    await _flush();
    expect(service.replies, hasLength(count + 1));
    expect(controller.phase, RequestPhase.verifying);
    return service.replies.last;
  }

  Future<_HeldReply> replay() async {
    final first = await scan();
    first.release.complete();
    await _flush();
    await controller.approve();
    expect(controller.phase, RequestPhase.responded);
    await controller.hideResponse();
    expect(controller.phase, RequestPhase.idle);
    return scan();
  }

  void disposeController() {
    if (_controllerDisposed) return;
    _controllerDisposed = true;
    controller.dispose();
  }

  Future<void> dispose() async {
    disposeController();
    for (final reply in service.replies) {
      if (!reply.release.isCompleted) reply.release.complete();
    }
    await _flush();
    await native.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  for (final replay in [false, true]) {
    test('inactive round ${replay ? 'replay' : 'review'} publishes the exact '
        'returned outcome only after resume', () async {
      if (replay) {
        await rig.dispose();
        rig = _Rig(replays: true);
      }
      final reply = replay ? await rig.replay() : await rig.scan();
      final controller = rig.controller;
      final acknowledgements = rig.native.roundScanAcknowledgements.length;
      var coveredPublication = false;
      controller.addListener(() {
        if (controller.covered &&
            (controller.review != null || controller.response != null)) {
          coveredPublication = true;
        }
      });

      controller.onLifecycle(AppLifecycleState.inactive);
      reply.release.complete();
      await _flush();
      expect(controller.covered, isTrue);
      expect(controller.phase, RequestPhase.verifying);
      expect(controller.review, isNull);
      expect(controller.response, isNull);
      expect(controller.canApprove, isFalse);

      controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();
      if (reply.outcome case SharedRoundReviewed(:final ready)) {
        expect(controller.phase, RequestPhase.reviewing);
        expect(controller.review, same(ready));
        expect(controller.canApprove, isTrue);
      } else if (reply.outcome case SharedRoundReplay(:final response)) {
        expect(controller.phase, RequestPhase.responded);
        expect(controller.response, same(response));
      } else {
        fail('Expected a decoded round review or replay');
      }
      expect(coveredPublication, isFalse);
      expect(rig.native.roundScanAcknowledgements, hasLength(acknowledgements));
      expect(rig.native.approvals, hasLength(replay ? 1 : 0));
      expect(rig.native.terminated, isEmpty);
    });
  }

  for (final background in [
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  ]) {
    test('inactive round outcome is revoked by ${background.name}', () async {
      final reply = await rig.scan();
      final id = rig.controller.operationId!;
      rig.controller.onLifecycle(AppLifecycleState.inactive);
      reply.release.complete();
      await _flush();
      rig.controller.onLifecycle(background);
      await _flush();
      rig.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();

      expect(rig.controller.phase, RequestPhase.idle);
      expect(rig.controller.hasOwner, isFalse);
      expect(rig.controller.review, isNull);
      expect(rig.controller.response, isNull);
      expect(rig.native.terminated, [id]);
      expect(rig.native.approvals, isEmpty);
    });
  }

  for (final replay in [false, true]) {
    test('inactive wait does not restart the returned '
        '${replay ? 'replay' : 'review'} lifetime', () async {
      await rig.dispose();
      rig = _Rig(timed: true, replays: replay);
      final reply = replay ? await rig.replay() : await rig.scan();
      rig.controller.onLifecycle(AppLifecycleState.inactive);
      reply.release.complete();
      await _flush();
      rig.now = const Duration(seconds: 30);
      rig.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();

      expect(rig.controller.remainingMs, 90000);
      if (reply.outcome case SharedRoundReviewed(:final ready)) {
        expect(rig.controller.review, same(ready));
      } else if (reply.outcome case SharedRoundReplay(:final response)) {
        expect(rig.controller.response, same(response));
      }
    });
  }

  test(
    'a tighter returned lifetime expires under the cover without publication',
    () async {
      await rig.dispose();
      rig = _Rig(timed: true);
      rig.native.transformReply = (method, value) =>
          method == 'acknowledgeSigningScanHidden'
          ? {
              ...value as Map,
              'lifetime': {'kind': 'timed', 'remainingMs': 1000},
            }
          : value;
      final reply = await rig.scan();
      var published = false;
      rig.controller.addListener(() {
        if (rig.controller.review != null || rig.controller.response != null) {
          published = true;
        }
      });
      rig.controller.onLifecycle(AppLifecycleState.inactive);
      reply.release.complete();
      await _flush();
      rig.now = const Duration(seconds: 2);
      rig.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();

      expect(published, isFalse);
      expect(rig.controller.hasOwner, isFalse);
      expect(rig.controller.phase, RequestPhase.idle);
      expect(rig.native.approvals, isEmpty);
    },
  );

  for (final terminal in [false, true]) {
    test(
      'close ${terminal ? 'with wallet-lock retirement' : 'and replacement'} '
      'revokes the held round outcome',
      () async {
        final reply = await rig.scan();
        final id = rig.controller.operationId!;
        rig.controller.onLifecycle(AppLifecycleState.inactive);
        reply.release.complete();
        await _flush();
        await rig.controller.close(terminal: terminal);
        expect(rig.controller.hasOwner, isFalse);

        rig.controller.onLifecycle(AppLifecycleState.resumed);
        final replacement = await rig.scan();
        final replacementId = rig.controller.operationId!;
        expect(replacementId, isNot(id));
        await _flush();
        expect(rig.controller.phase, RequestPhase.verifying);
        expect(rig.controller.review, isNull);
        expect(rig.controller.response, isNull);

        replacement.release.complete();
        await _flush();
        expect(rig.controller.review?.id, replacementId);
        expect(rig.native.approvals, isEmpty);
        expect(rig.native.roundScanAcknowledgements, [id, replacementId]);
      },
    );
  }

  test(
    'a native reply arriving after close cannot replace the new owner',
    () async {
      final old = await rig.scan();
      final oldId = rig.controller.operationId!;
      await rig.controller.close(terminal: true);
      final replacement = await rig.scan();
      final replacementId = rig.controller.operationId!;
      replacement.release.complete();
      await _flush();
      final review = rig.controller.review;
      old.release.complete();
      await _flush();

      expect(replacementId, isNot(oldId));
      expect(rig.controller.review, same(review));
      expect(review?.id, replacementId);
      expect(rig.controller.phase, RequestPhase.reviewing);
      expect(rig.native.approvals, isEmpty);
    },
  );

  test(
    'expiry while inactive revokes the returned round without refreshing it',
    () async {
      await rig.dispose();
      rig = _Rig(timed: true);
      final reply = await rig.scan();
      rig.controller.onLifecycle(AppLifecycleState.inactive);
      reply.release.complete();
      await _flush();
      rig.now = const Duration(seconds: 121);
      rig.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();

      expect(rig.controller.phase, RequestPhase.idle);
      expect(rig.controller.hasOwner, isFalse);
      expect(rig.controller.review, isNull);
      expect(rig.controller.response, isNull);
      expect(rig.native.approvals, isEmpty);
      expect(rig.native.roundScanAcknowledgements, hasLength(1));
    },
  );

  test(
    'dispose revokes the held round outcome without waiting for resume',
    () async {
      final reply = await rig.scan();
      rig.controller.onLifecycle(AppLifecycleState.inactive);
      reply.release.complete();
      await _flush();
      rig.disposeController();
      await _flush();

      expect(rig.controller.hasOwner, isFalse);
      expect(rig.controller.review, isNull);
      expect(rig.native.approvals, isEmpty);
    },
  );
}
