import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/ui/request_controller.dart';

import 'support/request_fakes.dart';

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
      final reviewed = controller.review!;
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
      expect(controller.review!.memoText, 'Binary memo');
      expect(controller.review!.external['action_index'], 1);
      expect(controller.review!.change['action_index'], 0);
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
