import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';

import 'support/connection_state_fake.dart';

Map<String, Object?> payload() => {
  'version': 1,
  'support': 'observed',
  'airplaneMode': 'on',
  'wifi': 'off',
  'bluetooth': 'off',
  'usbDebugging': 'unknown',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () =>
        messenger.setMockMethodCallHandler(PlatformNativeService.channel, null),
  );

  test(
    'strict normalized channel contract without custody serialization',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(PlatformNativeService.channel, (
        call,
      ) async {
        calls.add(call);
        return call.method == 'readConnectionSettings' ? payload() : null;
      });
      const service = PlatformConnectionStateService(
        platform: TargetPlatform.android,
      );
      expect((await service.read()).warning, isNull);
      await service.openSettings();
      expect(calls.map((c) => c.method), [
        'readConnectionSettings',
        'openConnectionSettings',
      ]);
      for (final call in calls) {
        expect(call.arguments, {'version': 1});
      }
    },
  );

  test('iOS and other platforms never invoke the connection channel', () async {
    messenger.setMockMethodCallHandler(
      PlatformNativeService.channel,
      (_) async => fail('No iOS connection API'),
    );
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    ]) {
      final service = PlatformConnectionStateService(platform: platform);
      expect((await service.read()).support, ConnectionSupport.staticOnly);
      await expectLater(service.openSettings(), throwsA(isA<NativeFailure>()));
    }
  });

  test('malformed, extra, raw and USB-off results are rejected', () {
    for (final value in <Object?>[
      null,
      [],
      {},
      {...payload()}..remove('wifi'),
      {...payload(), 'extra': 0},
      {...payload(), 'version': 1.0},
      {...payload(), 'version': 2},
      {...payload(), 'support': 'staticOnly'},
      {...payload(), 'wifi': 0},
      {...payload(), 'bluetooth': true},
      {...payload(), 'usbDebugging': 'off'},
      {...payload(), 'airplaneMode': 'safe'},
    ]) {
      expect(
        () => ConnectionObservation.fromNative(value),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('only observed causes appear in order; unknown remains distinct', () {
    expect(
      ConnectionObservation.fromNative({
        ...payload(),
        'airplaneMode': 'off',
        'wifi': 'on',
        'bluetooth': 'on',
        'usbDebugging': 'on',
      }).warning,
      'Airplane Mode is off. Wi-Fi is on. Bluetooth is on. USB debugging is on.',
    );
    expect(
      ConnectionObservation.fromNative({
        ...payload(),
        'wifi': 'unknown',
      }).warning,
      'Some connection settings could not be checked.',
    );
    expect(
      ConnectionObservation.fromNative({
        ...payload(),
        'wifi': 'on',
        'bluetooth': 'unknown',
      }).warning,
      'Wi-Fi is on. Some connection settings could not be checked.',
    );
    expect(quietConnections.warning, isNull);
    expect(
      const ConnectionObservation.unknown(ConnectionSupport.staticOnly).warning,
      isNull,
    );
  });

  test(
    'one initial foreground read and one per resumed; no inactive query or polling',
    () async {
      final fake = ConnectionFake();
      final controller = ConnectionStateController(fake);
      addTearDown(controller.dispose);
      for (final state in [
        AppLifecycleState.detached,
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        controller.onLifecycle(state);
      }
      await Future<void>.delayed(Duration.zero);
      expect(fake.reads, 0);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(fake.reads, 1);
      expect(controller.observation.warning, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.reads, 1);
      controller.onLifecycle(AppLifecycleState.inactive);
      controller.onLifecycle(AppLifecycleState.resumed);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(fake.reads, 3);
    },
  );

  test('newest read wins; inactive and disposed replies are ignored', () async {
    final fake = ConnectionFake();
    final replies = <Completer<ConnectionObservation>>[];
    fake.onRead = () {
      final c = Completer<ConnectionObservation>();
      replies.add(c);
      return c.future;
    };
    final controller = ConnectionStateController(fake);
    int notices = 0;
    controller.addListener(() => notices++);
    controller.onLifecycle(AppLifecycleState.resumed);
    controller.onLifecycle(AppLifecycleState.resumed);
    replies[1].complete(quietConnections);
    await Future<void>.delayed(Duration.zero);
    replies[0].complete(
      const ConnectionObservation.unknown(ConnectionSupport.observed),
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.observation, same(quietConnections));
    expect(notices, 1);
    controller.onLifecycle(AppLifecycleState.resumed);
    controller.onLifecycle(AppLifecycleState.inactive);
    replies[2].complete(
      const ConnectionObservation.unknown(ConnectionSupport.observed),
    );
    await Future<void>.delayed(Duration.zero);
    expect(notices, 1);
    controller.onLifecycle(AppLifecycleState.resumed);
    controller.dispose();
    replies[3].complete(quietConnections);
    controller.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(notices, 1);
    expect(fake.reads, 4);
  });

  test(
    'read failure is unknown; Settings return refreshes without polling',
    () async {
      final fake =
          ConnectionFake()
            ..onRead = () async => throw StateError('Do not expose');
      final controller = ConnectionStateController(fake);
      addTearDown(controller.dispose);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.observation.warning,
        'Some connection settings could not be checked.',
      );
      fake.onOpen =
          () async =>
              throw PlatformException(
                code: 'unavailable',
                message: 'Do not expose',
              );
      await controller.openSettings();
      expect(
        controllerMessageText(controller.settingsFailure!),
        'Connection settings could not be opened. Open system settings manually and check again.',
      );
      fake.onRead = null;
      controller.onLifecycle(AppLifecycleState.paused);
      await controller.openSettings();
      expect(fake.opens, 1);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(controller.observation, same(quietConnections));
      expect(controller.settingsFailure, isNull);
    },
  );

  test('static-only controller never reads, opens or warns', () async {
    final fake = ConnectionFake()..support = ConnectionSupport.staticOnly;
    final controller = ConnectionStateController(fake);
    addTearDown(controller.dispose);
    controller.onLifecycle(AppLifecycleState.resumed);
    await controller.openSettings();
    expect(fake.reads, 0);
    expect(fake.opens, 0);
    expect(controller.observation.warning, isNull);
  });
  test(
    'connection dispatch precedes QR preference and private busy checks',
    () {
      final source =
          File(
            'android/app/src/main/kotlin/com/chainapsis/seal/MainActivity.kt',
          ).readAsStringSync();
      final handler = source.substring(
        source.indexOf('.setMethodCallHandler { call, result ->'),
      );
      expect(
        handler.indexOf('ConnectionSettings.handle(this, call, result)'),
        lessThan(handler.indexOf('if (!qrPreferencePolicyReady')),
      );
      expect(
        handler.indexOf('ConnectionSettings.handle(this, call, result)'),
        lessThan(handler.indexOf('if (qrPreferenceRequestId != null')),
      );
    },
  );

  test(
    'Settings reply must be null, not an arbitrary success object',
    () async {
      messenger.setMockMethodCallHandler(
        PlatformNativeService.channel,
        (_) async => true,
      );
      const service = PlatformConnectionStateService(
        platform: TargetPlatform.android,
      );
      await expectLater(service.openSettings(), throwsA(isA<NativeFailure>()));
    },
  );

  test(
    'late Settings failure cannot overwrite a newer foreground observation',
    () async {
      final fake = ConnectionFake();
      final controller = ConnectionStateController(fake);
      addTearDown(controller.dispose);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      final pending = Completer<void>();
      fake.onOpen = () => pending.future;
      final opening = controller.openSettings();
      controller.onLifecycle(AppLifecycleState.inactive);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      pending.completeError(StateError('stale reply'));
      await opening;
      expect(controller.settingsFailure, isNull);
      expect(controller.observation, same(quietConnections));
      expect(fake.reads, 2);
      expect(fake.opens, 1);
    },
  );
}
