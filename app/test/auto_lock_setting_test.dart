import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/auto_lock_client.dart';
import 'package:vizor_vault/features/settings/state/auto_lock_controller.dart';

final class _Native implements AutoLockClient {
  AutoLockDelay value = AutoLockDelay.thirtySeconds;
  Object? readFailure;
  Future<AutoLockDelay> Function(AutoLockDelay)? save;
  int reads = 0;
  final writes = <AutoLockDelay>[];
  @override
  Future<AutoLockDelay> read() async {
    reads++;
    if (readFailure case final failure?) throw failure;
    return value;
  }

  @override
  Future<AutoLockDelay> set(AutoLockDelay delay) async {
    writes.add(delay);
    return save == null ? value = delay : await save!(delay);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final delay in AutoLockDelay.values) {
    test('exact native Auto-lock schema for ${delay.name}', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(
          call.arguments,
          call.method == 'autoLockRead'
              ? {'version': 1}
              : {'version': 1, 'delaySeconds': delay.seconds},
        );
        return {'version': 1, 'delaySeconds': delay.seconds};
      });
      final client = PlatformAutoLockClient();
      expect(await client.read(), delay);
      expect(await client.set(delay), delay);
    });
  }
  for (final reply in <Object?>[
    null,
    {'version': true, 'delaySeconds': 30},
    {'version': 1, 'delaySeconds': true},
    {'version': 1, 'delaySeconds': 30.0},
    {'version': 1, 'delaySeconds': 31},
    {'version': 1, 'delaySeconds': 30, 'extra': 1},
    {'delaySeconds': 30},
  ]) {
    test('invalid Auto-lock response is unavailable: $reply', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        PlatformAutoLockClient().read(),
        throwsA(isA<NativeFailure>()),
      );
    });
  }
  test('mismatched write readback is not success', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'delaySeconds': 60},
    );
    await expectLater(
      PlatformAutoLockClient().set(AutoLockDelay.immediately),
      throwsA(isA<NativeFailure>()),
    );
  });
  test(
    'unavailable native storage never becomes the default grace in Dart',
    () async {
      final service = _Native()
        ..readFailure = StateError('public fixture storage fault');
      final controller = AutoLockController(service);
      addTearDown(controller.dispose);
      expect(controller.delay, isNull);
      await controller.load();
      expect(controller.delay, isNull);
      expect(controller.failure, AutoLockSettingFailure.read);
    },
  );
  test(
    'write publishes only readback and reconciles lost reply once',
    () async {
      final service = _Native();
      final controller = AutoLockController(service);
      addTearDown(controller.dispose);
      await controller.load();
      final result = Completer<AutoLockDelay>();
      service.save = (_) => result.future;
      final saving = controller.set(AutoLockDelay.immediately);
      await controller.set(AutoLockDelay.oneMinute);
      expect(controller.delay, AutoLockDelay.thirtySeconds);
      service.value = AutoLockDelay.immediately;
      result.completeError(StateError('public fixture lost reply'));
      await saving;
      expect(service.writes, [AutoLockDelay.immediately]);
      expect(service.reads, 2);
      expect(controller.delay, AutoLockDelay.immediately);
      expect(controller.failure, AutoLockSettingFailure.save);
    },
  );
  test(
    'resume waits for an in-flight native write before authoritative reread',
    () async {
      final service = _Native();
      final controller = AutoLockController(service);
      addTearDown(controller.dispose);
      await controller.load();
      final result = Completer<AutoLockDelay>();
      service.save = (_) => result.future;
      final saving = controller.set(AutoLockDelay.oneMinute);
      controller.onLifecycle(AppLifecycleState.inactive);
      controller.onLifecycle(AppLifecycleState.paused);
      controller.onLifecycle(AppLifecycleState.resumed);
      expect(service.reads, 1);
      expect(controller.delay, isNull);
      service.value = AutoLockDelay.oneMinute;
      result.complete(service.value);
      await saving;
      await Future<void>.delayed(Duration.zero);
      expect(service.reads, 2);
      expect(controller.delay, AutoLockDelay.oneMinute);
      expect(service.writes, [AutoLockDelay.oneMinute]);
    },
  );
  test('disposed controller ignores late native value', () async {
    final service = _Native();
    final controller = AutoLockController(service);
    await controller.load();
    final result = Completer<AutoLockDelay>();
    service.save = (_) => result.future;
    final saving = controller.set(AutoLockDelay.oneMinute);
    controller.dispose();
    result.complete(AutoLockDelay.oneMinute);
    await saving;
    expect(controller.delay, AutoLockDelay.thirtySeconds);
  });
}
