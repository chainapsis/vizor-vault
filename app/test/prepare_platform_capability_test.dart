import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

class LockAdviceFake implements ScreenLockAdviceClient {
  LockAdviceFake(this.value);
  final ScreenLockAdvice value;
  int reads = 0;
  @override
  Future<ScreenLockAdvice> read() async {
    reads++;
    return value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      null,
    ),
  );
  test(
    'screen-lock advice keeps malformed and unavailable observations unknown',
    () async {
      const service = PlatformScreenLockAdviceClient();
      for (final (reply, expected) in <(Object?, ScreenLockAdvice)>[
        ({'version': 1, 'state': 'set'}, ScreenLockAdvice.set),
        ({'version': 1, 'state': 'notSet'}, ScreenLockAdvice.notSet),
        ({'version': 1, 'state': 'unknown'}, ScreenLockAdvice.unknown),
        ({'version': true, 'state': 'set'}, ScreenLockAdvice.unknown),
        ({'version': 1.0, 'state': 'set'}, ScreenLockAdvice.unknown),
        ({'version': 1, 'state': 'set', 'extra': 0}, ScreenLockAdvice.unknown),
        (null, ScreenLockAdvice.unknown),
      ]) {
        messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
          call,
        ) async {
          expect(call.method, 'readScreenLockAdvice');
          expect(call.arguments, {'version': 1});
          return reply;
        });
        expect(await service.read(), expected);
      }
      messenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      expect(await service.read(), ScreenLockAdvice.unknown);
    },
  );
  test('every Settings target is an enum projection and cellular never claims unknown data off', () async {
    final targets = <Object?>[];
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      expect(call.method, 'openConnectionSettings');
      expect((call.arguments as Map).keys.toSet(), {'version', 'target'});
      targets.add((call.arguments as Map)['target']);
      return null;
    });
    const service = PlatformConnectionStateClient(
      platform: TargetPlatform.android,
    );
    for (final target in ConnectionSettingsTarget.values) {
      await service.openSettings(target: target);
    }
    expect(
      targets,
      ConnectionSettingsTarget.values.map((e) => e.name).toList(),
    );
    for (final airplane in ConnectionSetting.values) {
      final o = ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: airplane,
        wifi: ConnectionSetting.off,
        bluetooth: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      expect(o.cellular, ConnectionSetting.unknown);
    }
  });
}
