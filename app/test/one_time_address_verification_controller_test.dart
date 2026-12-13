import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/settings/native/one_time_address_verification_client.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/features/settings/state/one_time_address_verification_controller.dart';

const _off = OneTimeAddressVerificationPreference(enabled: false);
const _on = OneTimeAddressVerificationPreference(enabled: true);

final class _Service implements OneTimeAddressVerificationClient {
  OneTimeAddressVerificationPreference value = _off;
  Future<OneTimeAddressVerificationPreference> Function(bool enabled)? save;
  Object? readFailure;
  int reads = 0;
  final writes = <bool>[];

  @override
  Future<OneTimeAddressVerificationPreference> read() async {
    reads++;
    if (readFailure case final failure?) throw failure;
    return value;
  }

  @override
  Future<OneTimeAddressVerificationPreference> set({
    required bool enabled,
  }) async {
    writes.add(enabled);
    if (save case final handler?) return handler(enabled);
    return value = enabled ? _on : _off;
  }
}

void main() {
  late _Service service;
  late OneTimeAddressVerificationController controller;

  setUp(() {
    service = _Service();
    controller = OneTimeAddressVerificationController(service);
  });
  tearDown(() => controller.dispose());

  test(
    'defaults off and publishes only an authoritative native value',
    () async {
      expect(controller.enabled, isFalse);
      expect(controller.available, isFalse);

      await controller.load();
      await controller.set(true);

      expect(controller.enabled, isTrue);
      expect(controller.available, isTrue);
      expect(service.writes, [true]);
    },
  );

  test('failed save reconciles once without replaying the mutation', () async {
    await controller.load();
    service.save = (enabled) async {
      service.value = _on;
      throw StateError('lost reply');
    };

    await controller.set(true);

    expect(service.writes, [true]);
    expect(service.reads, 2);
    expect(controller.enabled, isTrue);
    expect(
      controller.message?.code,
      ControllerMessageCode.experimentalSettingSaveFailed,
    );
  });

  test('failed save and read fail closed without blocking the app', () async {
    await controller.load();
    service.save = (_) async => throw StateError('save failed');
    service.readFailure = StateError('read failed');

    await controller.set(true);

    expect(controller.enabled, isFalse);
    expect(controller.available, isFalse);
    expect(controller.busy, isFalse);
    expect(
      controller.message?.code,
      ControllerMessageCode.experimentalSettingSaveFailed,
    );
  });

  test('explicit enable repairs an unreadable native setting', () async {
    service.readFailure = StateError('malformed record');
    await controller.load();
    expect(controller.enabled, isFalse);
    expect(controller.available, isFalse);

    service.readFailure = null;
    await controller.set(true);

    expect(service.writes, [true]);
    expect(controller.enabled, isTrue);
    expect(controller.message, isNull);
  });

  test(
    'duplicate and late results cannot publish an optimistic value',
    () async {
      await controller.load();
      final result = Completer<OneTimeAddressVerificationPreference>();
      service.save = (_) => result.future;
      final pending = controller.set(true);
      await controller.set(true);
      expect(service.writes, [true]);
      expect(controller.enabled, isFalse);

      result.complete(_on);
      await pending;
      expect(controller.enabled, isTrue);
    },
  );

  test('a result arriving after disposal is ignored', () async {
    final lateService = _Service();
    final lateController = OneTimeAddressVerificationController(lateService);
    await lateController.load();
    final result = Completer<OneTimeAddressVerificationPreference>();
    lateService.save = (_) => result.future;
    final pending = lateController.set(true);

    lateController.dispose();
    result.complete(_on);
    await pending;

    expect(lateController.enabled, isFalse);
  });
}
