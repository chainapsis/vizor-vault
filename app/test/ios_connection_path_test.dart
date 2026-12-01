import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const service = PlatformConnectionStateClient(platform: TargetPlatform.iOS);
  const channel = PlatformCapabilityClient.channel;
  Map<String, Object?> path(
    int generation,
    String status,
    List<Object?> types, [
    String location = 'unknown',
  ]) => {
    'version': 2,
    'generation': generation,
    'status': status,
    'interfaces': types,
    'locationServices': location,
  };
  Future<void> push(Object? value) => messenger.handlePlatformMessage(
    channel.name,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('connectionPathChanged', value),
    ),
    (_) {},
  );
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  const manual = 'Some connection settings could not be checked.';
  test('location and path are independent on iOS, including all unknown', () {
    for (final status in NetworkConnectionStatus.values) {
      for (final location in ConnectionSetting.values) {
        final interfaces = status == NetworkConnectionStatus.detected
            ? ['wifi']
            : <String>[];
        final result = ConnectionObservation.fromIosPath(
          path(1, status.name, interfaces, location.name),
          generation: 1,
        );
        expect(result.networkStatus, status);
        expect(result.locationServices, location);
        expect(result.airplaneMode, ConnectionSetting.unknown);
        expect(result.wifi, ConnectionSetting.unknown);
        expect(result.bluetooth, ConnectionSetting.unknown);
        expect(result.usbDebugging, UsbDebuggingSetting.unknown);
        expect(result.warningCauses, {
          if (status == NetworkConnectionStatus.detected)
            ConnectionWarningCause.networkDetected,
          if (location == ConnectionSetting.on)
            ConnectionWarningCause.locationServicesOn,
          ConnectionWarningCause.settingsUnknown,
        });
        expect(
          result.warning!.contains('Location Services is on.'),
          location == ConnectionSetting.on,
        );
      }
    }
  });
  test('iPhone path is an independent observation with strict shape and values', () {
    final valid = path(3, 'detected', ['wifi', 'cellular', 'wired', 'other']);
    final result = ConnectionObservation.fromIosPath(valid, generation: 3);
    expect(result.warningCauses, {
      ConnectionWarningCause.networkDetected,
      ConnectionWarningCause.settingsUnknown,
    });
    expect(
      result.warning,
      'Wi-Fi connection detected. Cellular connection detected. Wired connection detected. Network connection detected. $manual',
    );
    for (final value in [
      result.airplaneMode,
      result.wifi,
      result.cellular,
      result.bluetooth,
    ]) {
      expect(value, ConnectionSetting.unknown);
    }
    for (final invalid in [
      null,
      {...valid, 'extra': true},
      {...valid}..remove('interfaces'),
      {...valid, 'version': 2.0},
      {...valid, 'version': 1},
      {...valid}..remove('locationServices'),
      {...valid, 'locationServices': false},
      {...valid, 'generation': 3.0},
      {...valid, 'generation': 0},
      {...valid, 'generation': 2},
      path(3, 'offline', []),
      path(3, 'detected', ['wifi', 'wifi']),
      path(3, 'detected', ['loopback']),
      path(3, 'detected', [1]),
      path(3, 'unknown', ['wired']),
      path(3, 'notDetected', ['wifi']),
      {...valid, 'interfaces': 'wifi'},
    ]) {
      expect(
        () => ConnectionObservation.fromIosPath(invalid, generation: 3),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('unidentified detected path warns; an absent path and missing sample have distinct copy', () {
    for (final (status, copy) in [
      ('detected', 'Network connection detected.'),
      ('unknown', null),
      ('notDetected', 'No Wi-Fi, cellular or wired connection detected.'),
    ]) {
      final o = ConnectionObservation.fromIosPath(
        path(1, status, []),
        generation: 1,
      );
      expect(ModelCopy.connectionPath(o), copy);
      expect(o.warning, status == 'detected' ? '$copy $manual' : manual);
    }
  });

  test(
    'failed iPhone observation stays manual and a refresh can recover',
    () async {
      final calls = <String>[];
      var failStart = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'stopConnectionPath') return null;
        if (failStart) throw PlatformException(code: 'unavailable');
        return path((call.arguments as Map)['generation'] as int, 'detected', [
          'cellular',
        ]);
      });
      final controller = ConnectionStateController(service);
      addTearDown(controller.dispose);
      controller.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(controller.observation.support, ConnectionSupport.iosPath);
      expect(
        controller.observation.networkStatus,
        NetworkConnectionStatus.unknown,
      );
      expect(controller.observation.warning, manual);
      await expectLater(service.openSettings(), throwsA(isA<NativeFailure>()));
      failStart = false;
      await controller.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.observation.warning,
        'Cellular connection detected. $manual',
      );
      expect(calls, [
        'startConnectionPath',
        'stopConnectionPath',
        'startConnectionPath',
      ]);
    },
  );

  test('channel updates only the current foreground generation, including after a slow first reply', () async {
    final starts = <int>[], stops = <int>[];
    final first = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      expect(args.keys.toSet(), {'version', 'generation'});
      expect(args['version'], 2);
      final g = args['generation'] as int;
      if (call.method == 'stopConnectionPath') {
        stops.add(g);
        return null;
      }
      expect(call.method, 'startConnectionPath');
      starts.add(g);
      return starts.length == 1
          ? first.future
          : path(g, 'notDetected', [], 'off');
    });
    final controller = ConnectionStateController(service);
    controller.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    final g = starts.single;
    await push(path(g, 'detected', ['wifi'], 'on'));
    expect(controller.observation.locationServices, ConnectionSetting.on);
    expect(
      controller.observation.warning,
      'Wi-Fi connection detected. Location Services is on. $manual',
    );
    first.complete(path(g, 'notDetected', []));
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.observation.warning,
      'Wi-Fi connection detected. Location Services is on. $manual',
    );
    controller.onLifecycle(AppLifecycleState.inactive);
    expect(
      controller.observation.networkStatus,
      NetworkConnectionStatus.unknown,
    );
    await push(path(g, 'detected', ['cellular']));
    expect(controller.observation.warning, manual);
    controller.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(
      controller.observation.networkStatus,
      NetworkConnectionStatus.notDetected,
    );
    expect(controller.observation.locationServices, ConnectionSetting.off);
    final next = starts.last;
    expect(next, greaterThan(g));
    await push(path(g, 'detected', ['other']));
    expect(
      controller.observation.networkStatus,
      NetworkConnectionStatus.notDetected,
    );
    await push(path(next, 'detected', ['wired']));
    expect(
      controller.observation.warning,
      'Wired connection detected. $manual',
    );
    await push(path(next, 'unknown', ['wifi']));
    expect(
      controller.observation.networkStatus,
      NetworkConnectionStatus.unknown,
    );
    await push(path(next, 'detected', ['wifi']));
    expect(
      controller.observation.warning,
      'Wi-Fi connection detected. $manual',
    );
    controller.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(stops, [g, next]);
  });
}
