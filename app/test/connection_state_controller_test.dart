import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';

import 'support/connection_state_fake.dart';

Map<String, Object?> payload() => {
  'version': 2,
  'support': 'observed',
  'locationServices': 'off',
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
    () => messenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      null,
    ),
  );

  const manual = 'Some connection settings could not be checked.';
  test('Android preserves settings, leaves network unknown, and composes independent causes', () {
    for (final airplane in ConnectionSetting.values) {
      for (final wifi in ConnectionSetting.values) {
        for (final bluetooth in ConnectionSetting.values) {
          for (final location in ConnectionSetting.values) {
            for (final usb in UsbDebuggingSetting.values) {
              final result = ConnectionObservation.fromNative({
                ...payload(),
                'airplaneMode': airplane.name,
                'wifi': wifi.name,
                'bluetooth': bluetooth.name,
                'locationServices': location.name,
                'usbDebugging': usb.name,
              });
              expect(result.networkStatus, NetworkConnectionStatus.unknown);
              expect(result.interfaces, isEmpty);
              expect(result.locationServices, location);
              expect(result.warningCauses, {
                if (airplane == ConnectionSetting.off)
                  ConnectionWarningCause.airplaneModeOff,
                if (wifi == ConnectionSetting.on) ConnectionWarningCause.wifiOn,
                if (bluetooth == ConnectionSetting.on)
                  ConnectionWarningCause.bluetoothOn,
                if (location == ConnectionSetting.on)
                  ConnectionWarningCause.locationServicesOn,
                if (usb == UsbDebuggingSetting.on)
                  ConnectionWarningCause.usbDebuggingOn,
                ConnectionWarningCause.settingsUnknown,
              });
            }
          }
        }
      }
    }
  });
  test('Home admission only uses measured platform-specific causes', () {
    expect(
      ConnectionObservation.fromNative({
        ...payload(),
        'usbDebugging': 'on',
        'locationServices': 'unknown',
      }).homeBlockingCauses,
      isEmpty,
    );
    // Android Airplane Mode off can leave a cellular radio on that release
    // cannot observe, so it blocks like an enabled radio.
    expect(
      ConnectionObservation.fromNative({...payload(), 'airplaneMode': 'off'})
          .homeBlockingCauses,
      {ConnectionWarningCause.airplaneModeOff},
    );
    expect(
      ConnectionObservation.fromNative({
        ...payload(),
        'airplaneMode': 'unknown',
      }).homeBlockingCauses,
      isEmpty,
    );
    expect(
      ConnectionObservation.fromNative({
        ...payload(),
        'wifi': 'on',
        'bluetooth': 'on',
        'locationServices': 'on',
      }).homeBlockingCauses,
      {
        ConnectionWarningCause.wifiOn,
        ConnectionWarningCause.bluetoothOn,
        ConnectionWarningCause.locationServicesOn,
      },
    );
    expect(
      const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.cellular},
        ConnectionSetting.on,
      ).homeBlockingCauses,
      {
        ConnectionWarningCause.networkDetected,
        ConnectionWarningCause.locationServicesOn,
      },
    );
    for (final status in [
      NetworkConnectionStatus.unknown,
      NetworkConnectionStatus.notDetected,
    ]) {
      expect(
        ConnectionObservation.networkPath(status).homeBlockingCauses,
        isEmpty,
      );
      expect(
        ConnectionObservation.networkPath(
          status,
          const {},
          ConnectionSetting.on,
        ).homeBlockingCauses,
        {ConnectionWarningCause.locationServicesOn},
      );
    }
    expect(
      const ConnectionObservation.unknown(ConnectionSupport.staticOnly)
          .homeBlockingCauses,
      isEmpty,
    );
  });

  test(
    'strict normalized channel contract without custody serialization',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
        call,
      ) async {
        calls.add(call);
        return call.method == 'readConnectionSettings' ? payload() : null;
      });
      const service = PlatformConnectionStateClient(
        platform: TargetPlatform.android,
      );
      expect((await service.read()).warning, manual);
      await service.openSettings();
      expect(calls.map((c) => c.method), [
        'readConnectionSettings',
        'openConnectionSettings',
      ]);
      expect(calls[0].arguments, {'version': 2});
      expect(calls[1].arguments, {'version': 1, 'target': 'connections'});
    },
  );

  test(
    'desktop settings are static and do not invoke the connection channel',
    () async {
      messenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        (_) async => fail('Desktop connection settings are static'),
      );
      for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
        final service = PlatformConnectionStateClient(platform: platform);
        expect((await service.read()).support, ConnectionSupport.staticOnly);
        await expectLater(
          service.openSettings(),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('malformed, extra, raw and USB-off results are rejected', () {
    for (final value in <Object?>[
      null,
      [],
      {},
      {...payload()}..remove('wifi'),
      {...payload(), 'extra': 0},
      {...payload(), 'version': 2.0},
      {...payload(), 'version': 1},
      {...payload(), 'locationServices': 1},
      {...payload()}..remove('locationServices'),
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
      'Airplane Mode is off. Wi-Fi is on. Bluetooth is on. USB debugging is on. $manual',
    );
    expect(
      ConnectionObservation.fromNative({...payload(), 'wifi': 'unknown'})
          .warning,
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
    expect(quietConnections.warning, manual);
    expect(
      const ConnectionObservation.unknown(ConnectionSupport.staticOnly).warning,
      isNull,
    );
  });

  test('one initial foreground read and one per resumed; no inactive query or polling', () async {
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
    expect(controller.observation.warning, manual);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fake.reads, 1);
    controller.onLifecycle(AppLifecycleState.inactive);
    controller.onLifecycle(AppLifecycleState.resumed);
    controller.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(fake.reads, 3);
  });

  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    testWidgets('Android waits for a fresh observation after $state', (
      tester,
    ) async {
      final fake = ConnectionFake();
      final controller = ConnectionStateController(fake);
      addTearDown(controller.dispose);
      controller.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(controller.hasObservation, isTrue);
      final delayed = Completer<ConnectionObservation>();
      fake.onRead = () => delayed.future;
      controller.onLifecycle(state);
      controller.onLifecycle(AppLifecycleState.resumed);
      expect(controller.hasObservation, isFalse);
      expect(
        controller.observation.warningCauses,
        contains(ConnectionWarningCause.settingsUnknown),
      );
      await tester.pump(const Duration(milliseconds: 1501));
      expect(controller.hasObservation, isTrue);
      delayed.complete(quietConnections);
      await tester.pump();
      expect(
        controller.observation.warningCauses,
        contains(ConnectionWarningCause.settingsUnknown),
      );
    });
  }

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
    expect(notices, 2);
    expect(controller.hasObservation, isFalse);
    controller.onLifecycle(AppLifecycleState.resumed);
    replies[2].complete(quietConnections);
    await Future<void>.delayed(Duration.zero);
    expect(controller.hasObservation, isFalse);
    expect(
      controller.observation.warningCauses,
      contains(ConnectionWarningCause.settingsUnknown),
    );
    expect(notices, 2);
    controller.dispose();
    replies[3].complete(quietConnections);
    controller.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(notices, 2);
    expect(fake.reads, 4);
  });

  test(
    'read failure is unknown; Settings return refreshes without polling',
    () async {
      final fake = ConnectionFake()
        ..onRead = () async => throw StateError('Do not expose');
      final controller = ConnectionStateController(fake);
      addTearDown(controller.dispose);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.observation.warning,
        'Some connection settings could not be checked.',
      );
      fake.onOpen = () async => throw PlatformException(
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

  test('an iOS manual refresh waits for the new monitor observation', () async {
    final fake = ConnectionFake()
      ..support = ConnectionSupport.iosPath
      ..result = const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.wifi},
      );
    final controller = ConnectionStateController(fake);
    addTearDown(controller.dispose);
    controller.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.observation.networkStatus,
      NetworkConnectionStatus.detected,
    );
    fake.result = const ConnectionObservation.networkPath(
      NetworkConnectionStatus.notDetected,
      {},
      ConnectionSetting.off,
    );
    await controller.refresh();
    expect(controller.observation, same(fake.result));
  });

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
      final source = File(
        'android/app/src/main/kotlin/com/keplr/vizor/vault/MainActivity.kt',
      ).readAsStringSync();
      final channel = source.indexOf(
        'MethodChannel(CredentialWorkMessenger(flutterEngine.dartExecutor.binaryMessenger, '
        'registry::transportFailed), CHANNEL_NAME)',
      );
      expect(channel, greaterThanOrEqualTo(0));
      final handler = source.substring(channel);
      final dispatch = handler.indexOf(
        'ConnectionSettings.handle(this, call, result)',
      );
      expect(dispatch, greaterThanOrEqualTo(0));
      for (final gate in [
        'if (handleExperimentalSettingCall',
        'bootstrapExperimentalSettings()',
      ]) {
        expect(handler.indexOf(gate), greaterThan(dispatch), reason: gate);
      }
    },
  );

  test(
    'Settings reply must be null, not an arbitrary success object',
    () async {
      messenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        (_) async => true,
      );
      const service = PlatformConnectionStateClient(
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
