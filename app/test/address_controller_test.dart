import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/ui/address_controller.dart';
import 'package:vault/ui/private_operation.dart';

import 'support/address_fakes.dart';
import 'support/request_fakes.dart' show RequestCamera;

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late RecordingAddressService service;
  late RequestCamera camera;
  late AddressController controller;
  late Duration now;
  Completer<void>? hidden;
  Future<void> Function()? hiddenWait;
  var disposed = false;
  setUp(() {
    service = RecordingAddressService();
    camera = RequestCamera();
    now = Duration.zero;
    hidden = null;
    hiddenWait = null;
    disposed = false;
    controller = AddressController(
      service,
      camera: camera,
      now: () => now,
      waitForHiddenFrame:
          () => hiddenWait?.call() ?? hidden?.future ?? Future<void>.value(),
    );
  });
  tearDown(() async {
    if (hidden != null && !hidden!.isCompleted) hidden!.complete();
    await controller.close();
    if (!disposed) controller.dispose();
    await service.privacy.close();
  });
  void accept() {
    final handle = controller.scanHandle!;
    controller.acceptCameraResult(controller.operationId!, handle, {
      'ok': true,
      'handle': handle,
      'status': 'addressAccepted',
    });
  }

  test(
    'unified address preparation is silent and starts no second intake',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final adoption = controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': '1' * 64,
          'handle': '2' * 64,
          'lifetime': {'kind': 'untimed'},
        }, '1' * 64),
      confirmPresentation: () async {},
      );
      expect(controller.phase, AddressPhase.idle);
      expect(controller.hasOwner, isTrue);
      expect(notifications, 0);
      expect(camera.permissions, 0);
      expect(service.starts, isEmpty);
      expect(service.verifications, isEmpty);

      now = const Duration(minutes: 3);
      final prepared = controller.prepareUnifiedSelectionCommit(
        adoption,
        const UntimedQrLifetime(),
      );
      controller.commitUnifiedSelection(prepared);
      await settle();
      expect(notifications, greaterThan(0));
      expect(camera.permissions, 0);
      expect(service.starts, isEmpty);
      expect(service.verifications, ['1' * 64]);
      expect(controller.verification, isNotNull);
    },
  );

  test('address content waits for native image absence and ignores a late receipt after close', () async {
    final native = Completer<void>();
    var calls = 0;
    final adoption = controller.prepareUnifiedSelection(
      AddressScanSession.fromReply({
        'version': 1, 'id': '1' * 64, 'handle': '2' * 64,
        'lifetime': {'kind': 'untimed'},
      }, '1' * 64),
      confirmPresentation: () { calls++; return native.future; },
    );
    controller.commitUnifiedSelection(controller.prepareUnifiedSelectionCommit(
      adoption, const UntimedQrLifetime()));
    await settle();
    final value = controller.verification!;
    expect(controller.presentationPending, isTrue);
    final showing = controller.acknowledgeRenderedResult(value);
    await settle();
    expect(calls, 1);
    expect(controller.presentationPending, isTrue);
    final cleanup = controller.close();
    native.complete();
    await showing;
    await cleanup;
    expect(controller.hasOwner, isFalse);
    expect(controller.verification, isNull);
    expect(value.isClosed, isTrue);
  });

  test('address content actions release only after the exact native absence receipt', () async {
    final native = Completer<void>();
    var calls = 0;
    final adoption = controller.prepareUnifiedSelection(
      AddressScanSession.fromReply({
        'version': 1, 'id': '1' * 64, 'handle': '2' * 64,
        'lifetime': {'kind': 'untimed'},
      }, '1' * 64),
      confirmPresentation: () { calls++; return native.future; },
    );
    controller.commitUnifiedSelection(controller.prepareUnifiedSelectionCommit(
      adoption, const UntimedQrLifetime()));
    await settle();
    final showing = controller.acknowledgeRenderedResult(controller.verification!);
    await settle();
    expect(controller.presentationPending, isTrue);
    native.complete();
    await showing;
    expect(controller.presentationPending, isFalse);
    await controller.acknowledgeRenderedResult(controller.verification!);
    expect(calls, 1);
  });

  test(
    'selected address cancellation confirms after the hidden frame and joins duplicate close',
    () async {
      final trace = <String>[];
      hidden = Completer<void>();
      hiddenWait = () async {
        trace.add('hidden-start');
        await hidden!.future;
        trace.add('hidden-done');
      };
      service.onCancel = (_) async => trace.add('native-cancel');
      service.onAcknowledge = (_) async => trace.add('sdk-hidden');
      controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': '3' * 64,
          'handle': '4' * 64,
          'lifetime': {'kind': 'untimed'},
        }, '3' * 64),
        confirmPresentation: () async => trace.add('presentation-ack'),
      );

      final first = controller.closePresentation();
      final second = controller.closePresentation();
      await settle();
      expect(trace, ['native-cancel', 'hidden-start']);
      expect(service.acknowledgements, isEmpty);
      expect(service.retiring, {'3' * 64});

      hidden!.complete();
      expect(await first, PrivateCloseOutcome.released);
      expect(await second, PrivateCloseOutcome.released);
      expect(trace, [
        'native-cancel',
        'hidden-start',
        'hidden-done',
        'presentation-ack',
        'sdk-hidden',
      ]);
      expect(service.cancellations, ['3' * 64]);
      expect(service.acknowledgements, ['3' * 64]);
      expect(service.retiring, isEmpty);

      var successorConfirmations = 0;
      controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': '5' * 64,
          'handle': '6' * 64,
          'lifetime': {'kind': 'untimed'},
        }, '5' * 64),
        confirmPresentation: () async => successorConfirmations++,
      );
      expect(await controller.closePresentation(), PrivateCloseOutcome.released);
      expect(successorConfirmations, 1);
      expect(service.acknowledgements, ['3' * 64, '5' * 64]);
    },
  );

  test(
    'selected address cleanup does not repeat a completed presentation ACK',
    () async {
      var confirmations = 0;
      final adoption = controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': '7' * 64,
          'handle': '8' * 64,
          'lifetime': {'kind': 'untimed'},
        }, '7' * 64),
        confirmPresentation: () async => confirmations++,
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(
          adoption,
          const UntimedQrLifetime(),
        ),
      );
      await settle();
      await controller.acknowledgeRenderedResult(controller.verification!);
      expect(confirmations, 1);

      expect(await controller.closePresentation(), PrivateCloseOutcome.released);
      expect(confirmations, 1);
      expect(service.acknowledgements, ['7' * 64]);
      expect(service.retiring, isEmpty);
    },
  );

  test(
    'selected address cleanup joins an in-flight presentation ACK',
    () async {
      final confirmation = Completer<void>();
      var confirmations = 0;
      final adoption = controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': '9' * 64,
          'handle': 'a' * 64,
          'lifetime': {'kind': 'untimed'},
        }, '9' * 64),
        confirmPresentation: () {
          confirmations++;
          return confirmation.future;
        },
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(
          adoption,
          const UntimedQrLifetime(),
        ),
      );
      await settle();
      final rendered = controller.acknowledgeRenderedResult(
        controller.verification!,
      );
      await settle();

      final cleanup = controller.closePresentation();
      await settle();
      expect(confirmations, 1);
      expect(controller.phase, AddressPhase.closing);
      confirmation.complete();
      await rendered;
      expect(await cleanup, PrivateCloseOutcome.released);
      expect(confirmations, 1);
      expect(service.acknowledgements, ['9' * 64]);
      expect(service.retiring, isEmpty);
    },
  );

  test(
    'cleanup owns capture ACK after an early rendered attempt returns',
    () async {
      final hiddenFrames = <Completer<void>>[];
      var blockFrames = false;
      hiddenWait = () {
        if (!blockFrames) return Future<void>.value();
        final frame = Completer<void>();
        hiddenFrames.add(frame);
        return frame.future;
      };
      var confirmations = 0;
      final adoption = controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': 'b' * 64,
          'handle': 'c' * 64,
          'lifetime': {'kind': 'untimed'},
        }, 'b' * 64),
        confirmPresentation: () async => confirmations++,
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(
          adoption,
          const UntimedQrLifetime(),
        ),
      );
      await settle();

      blockFrames = true;
      final rendered = controller.acknowledgeRenderedResult(
        controller.verification!,
      );
      await settle();
      expect(hiddenFrames, hasLength(1));
      final cleanup = controller.closePresentation();
      await settle();
      expect(hiddenFrames, hasLength(2));
      expect(service.retiring, {'b' * 64});

      hiddenFrames.first.complete();
      await rendered;
      expect(confirmations, 0);
      hiddenFrames.last.complete();
      expect(await cleanup, PrivateCloseOutcome.released);
      expect(confirmations, 1);
      expect(service.acknowledgements, ['b' * 64]);
      expect(service.retiring, isEmpty);
    },
  );

  test(
    'selected address SDK hidden ACK failure stays blocked without duplication',
    () async {
      var confirmations = 0;
      service.onAcknowledge = (_) async {
        throw const NativeFailure('vault_storage');
      };
      controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': 'd' * 64,
          'handle': 'e' * 64,
          'lifetime': {'kind': 'untimed'},
        }, 'd' * 64),
        confirmPresentation: () async => confirmations++,
      );

      final first = controller.closePresentation();
      final second = controller.closePresentation();
      expect(await first, PrivateCloseOutcome.failed);
      expect(await second, PrivateCloseOutcome.failed);
      expect(confirmations, 1);
      expect(service.acknowledgements, ['d' * 64]);
      expect(service.retiring, {'d' * 64});
      expect(controller.hasCleanupFault, isTrue);
      expect(controller.phase, AddressPhase.blocked);
      expect(controller.message, AddressController.cleanupMessage);
      expect(
        () => controller.prepareUnifiedSelection(
          AddressScanSession.fromReply({
            'version': 1,
            'id': 'f' * 64,
            'handle': '0' * 64,
            'lifetime': {'kind': 'untimed'},
          }, 'f' * 64),
          confirmPresentation: () async {},
        ),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  test(
    'unified address commit preserves the prepared absolute deadline',
    () async {
      hidden = Completer<void>();
      final adoption = controller.prepareUnifiedSelection(
        AddressScanSession.fromReply({
          'version': 1,
          'id': '3' * 64,
          'handle': '4' * 64,
          'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        }, '3' * 64),
      confirmPresentation: () async {},
      );
      now = const Duration(seconds: 30);
      final prepared = controller.prepareUnifiedSelectionCommit(
        adoption,
        const TimedQrLifetime(Duration(seconds: 100)),
      );
      controller.commitUnifiedSelection(prepared);
      now = const Duration(seconds: 121);
      hidden!.complete();
      await settle();
      await settle();
      expect(service.verifications, isEmpty);
      expect(controller.message, AddressController.expiredMessage);
    },
  );

  test(
    'permission denial cannot reserve a native owner or retrieve a key',
    () async {
      camera.onPermission = () async => false;
      await controller.start();
      expect(service.starts, isEmpty);
      expect(service.verifications, isEmpty);
      expect(controller.canStart, isTrue);
    },
  );
  test(
    'candidate acceptance hides camera and waits for a rendered frame before native viewing verification',
    () async {
      await controller.start();
      hidden = Completer<void>();
      accept();
      await settle();
      expect(controller.scanHandle, isNull);
      expect(controller.phase, AddressPhase.verifying);
      expect(service.verifications, isEmpty);
      hidden!.complete();
      await settle();
      expect(service.verifications, hasLength(1));
      expect(controller.phase, AddressPhase.presenting);
      expect(controller.verification!.address, addressFields()['address']);
      hidden = null;
    },
  );
  test(
    'invalid candidate and stale or duplicate frames cannot start viewing verification',
    () async {
      await controller.start();
      final handle = controller.scanHandle!, id = controller.operationId!;
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressInvalid',
      });
      controller.acceptCameraResult('f' * 64, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressAccepted',
      });
      expect(controller.phase, AddressPhase.scanning);
      expect(
        controller.message,
        'This address may use a different network or unsupported format. Check the selected network in both apps, then scan a receiving address again.',
      );
      expect(service.verifications, isEmpty);
      accept();
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressAccepted',
      });
      await settle();
      expect(service.verifications, [id]);
    },
  );

  for (final errorAfterCleanup in [false, true]) {
    test(
      'native denial after cover retains its explanation after hidden cleanup: $errorAfterCleanup',
      () async {
        final read = Completer<AddressVerification>(), ack = Completer<void>();
        service.onVerify = (_, _) => read.future;
        service.onAcknowledge = (_) => ack.future;
        await controller.start();
        final id = controller.operationId!;
        accept();
        await settle();
        service.privacy.add(id);
        await settle();
        expect(controller.verification, isNull);
        expect(controller.phase, AddressPhase.closing);
        if (errorAfterCleanup) {
          ack.complete();
          await settle();
        }
        read.completeError(const NativeFailure('vault_denied'));
        await settle();
        if (!errorAfterCleanup) {
          ack.complete();
          await settle();
        }
        expect(controller.phase, AddressPhase.idle);
        expect(
          controller.message,
          'Authentication was cancelled. Start a new scan when you are ready.',
        );
        expect(service.acknowledgements, [id]);
        expect(controller.verification, isNull);
      },
    );
  }

  test(
    'late denial cannot change a replacement scan after native revocation',
    () async {
      final read = Completer<AddressVerification>();
      service.onVerify = (_, _) => read.future;
      await controller.start();
      final oldId = controller.operationId!;
      accept();
      await settle();
      service.privacy.add(oldId);
      await settle();
      await controller.start();
      final replacement = controller.operationId;
      read.completeError(const NativeFailure('vault_denied'));
      await settle();
      expect(controller.operationId, replacement);
      expect(replacement, isNot(oldId));
      expect(controller.phase, AddressPhase.scanning);
      expect(controller.message, isNull);
    },
  );
  test(
    'raw candidate or extra camera fields are rejected before native viewing access',
    () async {
      await controller.start();
      final handle = controller.scanHandle!, id = controller.operationId!;
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressAccepted',
        'address': addressFields()['address'],
      });
      await settle();
      expect(service.verifications, isEmpty);
      expect(service.cancellations, [id]);
      expect(controller.hasOwner, isFalse);
    },
  );
  test(
    'inactivity revokes viewing verification and closes a late result',
    () async {
      final pending = Completer<AddressVerification>();
      service.onVerify = (_, _) => pending.future;
      await controller.start();
      final id = controller.operationId!, handle = controller.scanHandle!;
      accept();
      await settle();
      controller.onLifecycle(AppLifecycleState.inactive);
      final value = addressResult(id, handle);
      pending.complete(value);
      await settle();
      expect(controller.covered, isTrue);
      expect(controller.verification, isNull);
      expect(value.isClosed, isTrue);
      controller.onLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(controller.verification, isNull);
      expect(controller.hasOwner, isFalse);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
    },
  );
  test(
    'background cancels pending protected access and clears every late private result',
    () async {
      final pending = Completer<AddressVerification>();
      service.onVerify = (_, _) => pending.future;
      await controller.start();
      final id = controller.operationId!, handle = controller.scanHandle!;
      accept();
      await settle();
      controller.onLifecycle(AppLifecycleState.paused);
      await settle();
      final value = addressResult(id, handle);
      pending.complete(value);
      await settle();
      expect(value.isClosed, isTrue);
      expect(controller.verification, isNull);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
    },
  );
  test(
    'original deadline rejects a completed verification and never renews for authentication',
    () async {
      final pending = Completer<AddressVerification>();
      service.onVerify = (_, _) => pending.future;
      await controller.start();
      final id = controller.operationId!, handle = controller.scanHandle!;
      accept();
      await settle();
      now = AddressController.lifetime;
      final value = addressResult(id, handle);
      pending.complete(value);
      await settle();
      expect(value.isClosed, isTrue);
      expect(controller.verification, isNull);
      expect(controller.message, AddressController.expiredMessage);
    },
  );
  test(
    'hide precedes synchronous revocation and exact hidden ACK waits for the frame',
    () async {
      await controller.start();
      accept();
      await settle();
      final value = controller.verification!, id = controller.operationId!;
      hidden = Completer<void>();
      service.onCancel = (id) async {
        expect(controller.verification, isNull);
        service.privacy.add(id);
      };
      final first = controller.close();
      final second = controller.close();
      expect(identical(first, second), isTrue);
      await settle();
      expect(value.isClosed, isTrue);
      expect(controller.phase, AddressPhase.closing);
      expect(service.acknowledgements, isEmpty);
      hidden!.complete();
      await first;
      hidden = null;
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
      expect(controller.canStart, isTrue);
    },
  );
  test(
    'stale start replies and privacy events cannot touch a replacement address scan',
    () async {
      final first = Completer<AddressScanSession>();
      service.onStart = (_) => first.future;
      final starting = controller.start();
      await settle();
      final oldId = controller.operationId!;
      await controller.close();
      service.onStart = null;
      await controller.start();
      final replacement = controller.operationId;
      first.complete(RecordingAddressService.session(oldId, 1));
      await starting;
      service.privacy.add(oldId);
      await settle();
      expect(controller.operationId, replacement);
      expect(controller.phase, AddressPhase.scanning);
      expect(service.cancellations, [oldId]);
    },
  );
  test(
    'unconfirmed hidden cleanup blocks another operation even after native revoke succeeds',
    () async {
      await controller.start();
      service.onAcknowledge =
          (_) async => throw const NativeFailure('vault_storage');
      await controller.close();
      expect(controller.hasCleanupFault, isTrue);
      expect(controller.canStart, isFalse);
      await controller.start();
      expect(service.starts, hasLength(1));
      expect(controller.message, AddressController.cleanupMessage);
    },
  );
  test(
    'disposal erases a later authentication result without publishing or replacing cleanup',
    () async {
      final pending = Completer<AddressVerification>();
      service.onVerify = (_, _) => pending.future;
      await controller.start();
      final id = controller.operationId!, handle = controller.scanHandle!;
      accept();
      await settle();
      controller.dispose();
      disposed = true;
      await settle();
      final value = addressResult(id, handle);
      pending.complete(value);
      await settle();
      expect(value.isClosed, isTrue);
      expect(service.cancellations, [id]);
      expect(service.acknowledgements, [id]);
    },
  );
}
