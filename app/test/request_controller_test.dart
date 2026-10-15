import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/data/review.dart';
import 'package:seal/data/signing_response_display.dart';
import 'package:seal/ui/request_controller.dart';

import 'support/request_fakes.dart';
import 'support/independent_batch_fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late RecordingReviewScanService service;
  late RequestCamera camera;
  late RequestController controller;
  late Duration now;
  Completer<void>? hidden;
  var disposed = false;
  setUp(() {
    service = RecordingReviewScanService();
    camera = RequestCamera();
    now = Duration.zero;
    hidden = null;
    disposed = false;
    controller = RequestController(
      service,
      camera: camera,
      now: () => now,
      waitForHiddenFrame: () => hidden?.future ?? Future<void>.value(),
    );
  });
  tearDown(() async {
    if (hidden != null && !hidden!.isCompleted) hidden!.complete();
    await controller.close();
    if (!disposed) controller.dispose();
    await service.privacy.close();
  });

  Future<void> reviewed() async {
    await controller.start();
    final id = controller.operationId!;
    final handle = controller.scanHandle!;
    controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
    expect(controller.canApprove, isTrue);
  }

  for (final error in ['wrong_network', 'unknown_private_payload']) {
    test('$error rejects before review with bounded public guidance', () async {
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(id, handle, {'ok': false, 'error': error});
      await settle();
      expect(controller.review, isNull);
      expect(controller.response, isNull);
      expect(controller.canApprove, isFalse);
      expect(service.approvals, isEmpty);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
      expect(
        controller.message,
        error == 'wrong_network'
            ? RequestController.wrongNetworkMessage
            : 'QR request rejected or camera unavailable. Start a new scan.',
      );
      expect(controller.message, isNot(contains(error)));
    });
  }

  test('selected profile is frozen for one owner and rejects a cross-profile review', () async {
    controller.selectProfile(ReviewScanProfile.multipleRecipientV1);
    await controller.start();
    expect(service.startProfiles, [ReviewScanProfile.multipleRecipientV1]);
    expect(controller.operationProfile, ReviewScanProfile.multipleRecipientV1);

    controller.selectProfile(ReviewScanProfile.ordinary);
    expect(controller.selectedProfile, ReviewScanProfile.multipleRecipientV1);
    final id = controller.operationId!;
    final handle = controller.scanHandle!;
    controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
    await settle();

    expect(controller.review, isNull);
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, [id]);
    expect(controller.phase, RequestPhase.idle);
  });

  test('independent batch profile retains one parent owner through complete approval', () async {
    controller.selectProfile(ReviewScanProfile.independentTransactionBatchV1);
    await controller.start();
    final id = controller.operationId!;
    final handle = controller.scanHandle!;
    final result = independentBatchReview()..['handle'] = handle;
    controller.acceptCameraResult(id, handle, result);

    expect(service.startProfiles, [
      ReviewScanProfile.independentTransactionBatchV1,
    ]);
    expect(
      controller.operationProfile,
      ReviewScanProfile.independentTransactionBatchV1,
    );
    expect(controller.review, isA<IndependentBatchReview>());
    expect(controller.canApprove, isTrue);

    await controller.approve();
    expect(service.approvals, [id]);
    expect(controller.phase, RequestPhase.responded);
    expect(
      controller.response?.requestId,
      (controller.review! as IndependentBatchReview).batchIdHex,
    );
  });

  test(
    'scan acknowledgement hides QR and waits for exact cleanup before handoff',
    () async {
      for (final fault in [false, true]) {
        await reviewed();
        await controller.approve();
        final display = controller.response!;
        hidden = Completer<void>();
        final acknowledgements = service.acknowledgements.length;
        if (fault) {
          service.onAcknowledge = (_) async =>
              throw const NativeFailure('vault_storage');
        }
        final completion = controller.acknowledgeResponse();
        await controller.acknowledgeResponse();
        await settle();
        expect(controller.phase, RequestPhase.closing);
        expect(display.isClosed, isTrue);
        expect(service.acknowledgements, hasLength(acknowledgements));
        hidden!.complete();
        await completion;
        hidden = null;
        expect(
          controller.phase,
          fault ? RequestPhase.blocked : RequestPhase.handoff,
        );
        expect(controller.hasUnconfirmedResponse, isFalse);
        if (!fault) expect(controller.message, isNull);
        expect(service.acknowledgements, hasLength(acknowledgements + 1));
        await controller.close();
      }
    },
  );

  test('deliberate approval is once and response closure erases modules before revoke', () async {
    await reviewed();
    final pending = Completer<SigningResponseDisplay>();
    service.onApprove = (id, review) => pending.future;
    final approving = controller.approve();
    await controller.approve();
    expect(service.approvals, hasLength(1));
    expect(controller.phase, RequestPhase.authorizing);
    final display = responseDisplayFixture(
      controller.operationId!,
      controller.review!,
    );
    pending.complete(display);
    await approving;
    expect(controller.phase, RequestPhase.responded);
    expect(controller.response, same(display));
    service.onCancel = (_) async {
      expect(display.isClosed, isTrue);
      expect(controller.response, isNull);
    };
    await controller.close();
    expect(display.frames.single.isDark(0, 0), isFalse);
    expect(service.acknowledgements, hasLength(1));
    expect(controller.message, RequestController.unconfirmedResponseMessage);
    expect(controller.hasUnconfirmedResponse, isTrue);
  });

  test('signed response route close hides immediately and retains only public ambiguity through exact cleanup', () async {
    await reviewed();
    await controller.approve();
    final id = controller.operationId!;
    final display = controller.response!;
    hidden = Completer<void>();
    service.onCancel = (cancelled) async {
      expect(cancelled, id);
      expect(display.isClosed, isTrue);
      expect(controller.response, isNull);
      expect(controller.review, isNull);
      expect(controller.message, RequestController.unconfirmedResponseMessage);
    };

    final closing = controller.close();
    expect(display.isClosed, isTrue);
    expect(controller.response, isNull);
    expect(controller.review, isNull);
    expect(controller.phase, RequestPhase.closing);
    expect(controller.hasUnconfirmedResponse, isTrue);
    expect(service.acknowledgements, isEmpty);

    hidden!.complete();
    await closing;
    hidden = null;
    expect(controller.phase, RequestPhase.idle);
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, [id]);
    expect(controller.message, RequestController.unconfirmedResponseMessage);
    expect(controller.message, isNot(contains(id)));
    expect(controller.hasUnconfirmedResponse, isTrue);

    await controller.close();
    expect(controller.message, isNull);
    expect(controller.hasUnconfirmedResponse, isTrue);
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, [id]);

    service.onCancel = null;
    controller.selectProfile(ReviewScanProfile.multipleRecipientV1);
    expect(controller.hasUnconfirmedResponse, isTrue);
    await controller.start();
    expect(controller.message, isNull);
  });

  test('background then route close keeps ambiguity and retires the exact owner once', () async {
    await reviewed();
    await controller.approve();
    final id = controller.operationId!;
    final display = controller.response!;

    controller.onLifecycle(AppLifecycleState.paused);
    expect(controller.covered, isTrue);
    expect(display.isClosed, isTrue);
    expect(controller.response, isNull);
    expect(controller.hasUnconfirmedResponse, isTrue);
    await settle();
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, [id]);

    controller.onLifecycle(AppLifecycleState.resumed);
    expect(controller.covered, isFalse);
    expect(controller.phase, RequestPhase.idle);
    expect(controller.message, RequestController.unconfirmedResponseMessage);

    await controller.close();
    expect(controller.message, isNull);
    expect(controller.hasUnconfirmedResponse, isTrue);
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, [id]);
  });

  test(
    'unsigned cancellation does not claim a signed response may exist',
    () async {
      await controller.start();
      final id = controller.operationId!;

      await controller.close();

      expect(controller.phase, RequestPhase.idle);
      expect(controller.message, isNull);
      expect(controller.hasUnconfirmedResponse, isFalse);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
    },
  );

  test('pending native auth inactivity hides data until resumed; real background retires', () async {
    for (final background in [false, true]) {
      await reviewed();
      final pending = Completer<SigningResponseDisplay>();
      service.onApprove = (_, _) => pending.future;
      final id = controller.operationId!;
      final display = responseDisplayFixture(id, controller.review!);
      final approving = controller.approve();
      controller.onLifecycle(AppLifecycleState.inactive);
      if (background) controller.onLifecycle(AppLifecycleState.paused);
      pending.complete(display);
      await settle();
      expect(controller.response, isNull);
      controller.onLifecycle(AppLifecycleState.resumed);
      await approving;
      expect(display.isClosed, background);
      expect(
        controller.phase,
        background ? RequestPhase.idle : RequestPhase.responded,
      );
      await controller.close();
    }
  });

  test(
    'stale signing success erases only its display and preserves a replacement',
    () async {
      await reviewed();
      final pending = Completer<SigningResponseDisplay>();
      service.onApprove = (_, _) => pending.future;
      final display = responseDisplayFixture(
        controller.operationId!,
        controller.review!,
      );
      final approving = controller.approve();
      await controller.close();
      await reviewed();
      final replacement = controller.operationId;
      pending.complete(display);
      await approving;
      expect(display.isClosed, isTrue);
      expect(controller.operationId, replacement);
      expect(controller.phase, RequestPhase.reviewing);
      expect(service.cancellations, hasLength(1));
      expect(service.acknowledgements, hasLength(1));
    },
  );

  test(
    'original deadline before approval or response never renews or exports',
    () async {
      await reviewed();
      now = RequestController.lifetime;
      await controller.approve();
      expect(service.approvals, isEmpty);
      expect(controller.message, RequestController.expiredMessage);
      now = Duration.zero;
      await reviewed();
      final pending = Completer<SigningResponseDisplay>();
      service.onApprove = (_, _) => pending.future;
      final display = responseDisplayFixture(
        controller.operationId!,
        controller.review!,
      );
      final approving = controller.approve();
      now = RequestController.lifetime;
      pending.complete(display);
      await approving;
      expect(display.isClosed, isTrue);
      expect(controller.response, isNull);
      expect(controller.message, RequestController.expiredMessage);
    },
  );

  test(
    'denial and synchronous native privacy revocation never retry signing',
    () async {
      await reviewed();
      service.onApprove = (id, _) async {
        service.privacy.add(id);
        throw const NativeFailure('vault_denied');
      };
      await controller.approve();
      await controller.close();
      expect(service.approvals, hasLength(1));
      expect(service.cancellations, hasLength(1));
      expect(service.acknowledgements, hasLength(1));
      expect(controller.review, isNull);
      expect(controller.response, isNull);
    },
  );

  test('permission precedes protected start and inactive permission has no native owner', () async {
    final permission = Completer<bool>();
    camera.onPermission = () => permission.future;
    final start = controller.start();
    expect(controller.phase, RequestPhase.permission);
    controller.onLifecycle(AppLifecycleState.inactive);
    permission.complete(true);
    await settle();
    expect(service.starts, isEmpty);
    expect(controller.hasOwner, isFalse);
    controller.onLifecycle(AppLifecycleState.resumed);
    await start;
    expect(service.starts, hasLength(1));
    expect(controller.phase, RequestPhase.scanning);
  });

  test(
    'permission denial or actual background never opens a protected account',
    () async {
      camera.onPermission = () async => false;
      await controller.start();
      expect(service.starts, isEmpty);
      expect(controller.canStart, isTrue);
      final permission = Completer<bool>();
      camera.onPermission = () => permission.future;
      final start = controller.start();
      controller.onLifecycle(AppLifecycleState.paused);
      permission.complete(true);
      await start;
      controller.onLifecycle(AppLifecycleState.resumed);
      expect(service.starts, isEmpty);
      expect(controller.canStart, isTrue);
    },
  );

  test('authentication result stays hidden until resume within its original deadline', () async {
    final authentication = Completer<ReviewScanSession>();
    service.onStart = (_) => authentication.future;
    final start = controller.start();
    await settle();
    final id = service.starts.single;
    controller.onLifecycle(AppLifecycleState.inactive);
    authentication.complete(RecordingReviewScanService.session(id, 1));
    await settle();
    expect(controller.scanHandle, isNull);
    expect(controller.covered, isTrue);
    now = const Duration(seconds: 119);
    controller.onLifecycle(AppLifecycleState.resumed);
    await start;
    expect(controller.scanHandle, isNotNull);
    now = RequestController.lifetime;
    controller.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(controller.scanHandle, isNull);
    expect(controller.message, RequestController.expiredMessage);
  });

  test('background cancels pending auth; late success cannot publish or touch replacement', () async {
    final authentication = Completer<ReviewScanSession>();
    service.onStart = (_) => authentication.future;
    final pending = controller.start();
    await settle();
    final old = service.starts.single;
    hidden = Completer<void>();
    controller.onLifecycle(AppLifecycleState.hidden);
    await settle();
    expect(controller.phase, RequestPhase.closing);
    expect(service.cancellations, [old]);
    expect(service.acknowledgements, isEmpty);
    hidden!.complete();
    await settle();
    controller.onLifecycle(AppLifecycleState.resumed);
    service.onStart = null;
    await controller.start();
    final current = controller.operationId;
    final handle = controller.scanHandle;
    service.onCancel = (id) async {
      if (id == old) throw const NativeFailure('stale-provider-error');
    };
    authentication.complete(RecordingReviewScanService.session(old, 1));
    await pending;
    expect(controller.operationId, current);
    expect(controller.scanHandle, handle);
    expect(service.cancellations, [old]);
    expect(service.acknowledgements, [old]);
  });

  test('native revocation hides immediately and duplicate callbacks join one hidden ACK', () async {
    await controller.start();
    final id = controller.operationId!;
    final handle = controller.scanHandle!;
    controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
    expect(controller.review, isNotNull);
    hidden = Completer<void>();
    service.onCancel = (id) async {
      service.privacy.add(id);
    };
    service.privacy.add(id);
    expect(controller.review, isNull);
    expect(controller.scanHandle, isNull);
    expect(controller.phase, RequestPhase.closing);
    await settle();
    service.privacy.add(id);
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, isEmpty);
    expect(controller.canStart, isFalse);
    hidden!.complete();
    await settle();
    expect(service.acknowledgements, [id]);
    expect(controller.canStart, isTrue);
  });

  test(
    'stale revocations and camera callbacks preserve the replacement',
    () async {
      await controller.start();
      final oldId = controller.operationId!;
      final oldHandle = controller.scanHandle!;
      await controller.close();
      await controller.start();
      final currentId = controller.operationId!;
      final currentHandle = controller.scanHandle!;
      service.privacy.add(oldId);
      controller.acceptCameraResult(
        oldId,
        oldHandle,
        requestReviewFixture(oldHandle),
      );
      expect(controller.operationId, currentId);
      expect(controller.scanHandle, currentHandle);
      expect(controller.review, isNull);
      expect(service.cancellations, [oldId]);
    },
  );

  test(
    'final native review is immutable and later frames cannot change it',
    () async {
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      final original = requestReviewFixture(handle);
      controller.acceptCameraResult(id, handle, original);
      final reviewed = controller.review! as TransactionReview;
      final amount = reviewed.external['amount_zat'];
      original['review']['external']['amount_zat'] = 1;
      expect(reviewed.external['amount_zat'], amount);
      expect(() => reviewed.external['amount_zat'] = 1, throwsUnsupportedError);
      controller.acceptCameraResult(id, handle, {'ok': false});
      expect(controller.review, same(reviewed));
      expect(controller.phase, RequestPhase.reviewing);
    },
  );

  test(
    'progress is bounded and an invalid final result retires its exact owner',
    () async {
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'incomplete',
        'uniqueFragments': 1,
        'expectedFragments': 3,
      });
      expect(controller.uniqueFragments, 1);
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'incomplete',
        'uniqueFragments': 2,
        'expectedFragments': 4,
      });
      await settle();
      expect(controller.scanHandle, isNull);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
    },
  );

  test(
    'deadline is enforced on a frame without waiting for the UI timer',
    () async {
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      now = RequestController.lifetime;
      controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
      expect(controller.review, isNull);
      await settle();
      expect(controller.message, RequestController.expiredMessage);
      expect(service.cancellations, [id]);
    },
  );

  test('native revocation before start reply never publishes and waits for hidden cleanup', () async {
    final authentication = Completer<ReviewScanSession>();
    service.onStart = (_) => authentication.future;
    final pending = controller.start();
    await settle();
    final id = service.starts.single;
    hidden = Completer<void>();
    service.privacy.add(id);
    authentication.complete(RecordingReviewScanService.session(id, 1));
    await settle();
    expect(controller.scanHandle, isNull);
    expect(service.acknowledgements, isEmpty);
    hidden!.complete();
    await pending;
    expect(service.cancellations, [id]);
    expect(service.acknowledgements, [id]);
    expect(controller.canStart, isTrue);
  });

  test(
    'disposal revokes but cannot acknowledge before a replacement frame',
    () async {
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
      hidden = Completer<void>();
      controller.dispose();
      disposed = true;
      expect(controller.review, isNull);
      await settle();
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, isEmpty);
      hidden!.complete();
      await settle();
      expect(service.acknowledgements, [id]);
    },
  );

  test(
    'supported action positions and future memo bytes remain reviewable',
    () async {
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      final value = requestReviewFixture(handle);
      final fields = value['review'] as Map<String, dynamic>;
      fields['external']['action_index'] = 1;
      fields['change']['action_index'] = 0;
      fields['inputs'].single['action_index'] = 1;
      fields['external']['memo'] = List<int>.filled(512, 0)
        ..[0] = 0xf6
        ..[1] = 1;
      fields['external']['memo_kind'] = 'arbitrary';
      controller.acceptCameraResult(id, handle, value);
      expect(controller.phase, RequestPhase.reviewing);
      final review = controller.review! as TransactionReview;
      expect(review.memoText, 'Binary memo');
      expect(review.external['action_index'], 1);
      expect(review.change['action_index'], 0);
    },
  );

  test(
    'malformed native review fields fail before private rendering',
    () async {
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (v) => v['fee_zat'] = -1,
        (v) => v['external']['amount_zat'] = 1.0,
        (v) => v['external']['address'] = 'recipient\nspoof',
        (v) => v['external']['memo_kind'] = 'unknown',
        (v) => v['change']['amount_zat'] = 1,
        (v) => v['action_count'] = 2.0,
        (v) => v['expiry_height'] = 'height',
        (v) => v['account_commitment'] = [],
        (v) => v['transaction_version'] = 5,
        (v) => v['transaction_version'] = 6.0,
        (v) => v['consensus_branch_id'] = 0,
        (v) => v['consensus_branch_id'] = 933566043.0,
        (v) => v['change']['action_index'] = v['external']['action_index'],
        (v) => v['inputs'].add(
          Map<String, dynamic>.from(v['inputs'].first)
            ..['value_zat'] = 0
            ..['action_index'] = 1,
        ),
        (v) => v['change']['memo_kind'] = 'text',
        (v) => v['change']['memo'][1] = 1,
        (v) => v['external']['memo_kind'] = 'empty',
      ]) {
        await controller.start();
        final id = controller.operationId!;
        final handle = controller.scanHandle!;
        final value = requestReviewFixture(handle);
        mutate(value['review'] as Map<String, dynamic>);
        controller.acceptCameraResult(id, handle, value);
        expect(controller.review, isNull);
        expect(controller.phase, RequestPhase.closing);
        await controller.close();
        expect(service.acknowledgements.last, id);
      }
    },
  );

  for (final failure in ['revoke', 'frame', 'ack']) {
    test('$failure cleanup failure blocks replacement custody', () async {
      if (failure == 'frame') {
        controller.dispose();
        controller = RequestController(
          service,
          camera: camera,
          waitForHiddenFrame: () async => throw StateError('frame unavailable'),
        );
      }
      await controller.start();
      if (failure == 'revoke') {
        service.onCancel = (_) async =>
            throw const NativeFailure('scan_cleanup');
      }
      if (failure == 'ack') {
        service.onAcknowledge = (_) async =>
            throw const NativeFailure('vault_storage');
      }
      await controller.close();
      expect(controller.phase, RequestPhase.blocked);
      expect(controller.message, RequestController.cleanupMessage);
      await controller.start();
      expect(service.starts, hasLength(1));
      if (failure != 'ack') expect(service.acknowledgements, isEmpty);
    });
  }
}
