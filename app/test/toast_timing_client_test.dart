import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/toast_timing_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const client = PlatformToastTimingClient();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, null);
  });

  test(
    'non-Android platforms use four seconds without invoking native',
    () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
        _,
      ) async {
        calls++;
        return {'version': 1, 'milliseconds': 12_000};
      });
      for (final platform in TargetPlatform.values) {
        if (platform == TargetPlatform.android) continue;
        debugDefaultTargetPlatformOverride = platform;
        expect(await client.recommendedDuration(), const Duration(seconds: 4));
      }
      expect(calls, 0);
    },
  );

  test(
    'Android requests the fixed toast timing and accepts Int32 replies',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final milliseconds in [4_000, 12_000, 0x7fffffff]) {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
          call,
        ) async {
          calls.add(call);
          return {'version': 1, 'milliseconds': milliseconds};
        });
        expect(
          await client.recommendedDuration(),
          Duration(milliseconds: milliseconds),
        );
        expect(calls, hasLength(1));
        expect(calls.single.method, 'recommendedToastTimeout');
        expect(calls.single.arguments, {'version': 1});
      }
    },
  );

  test(
    'Android rejects malformed replies and durations outside its contract',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      for (final reply in <Object?>[
        null,
        4_000,
        '4000',
        <Object?>[],
        <String, Object?>{},
        {'version': 1},
        {'milliseconds': 4_000},
        {'version': 1, 'milliseconds': 4_000, 'extra': true},
        {'version': 1, 'duration': 4_000},
        {'version': 1.0, 'milliseconds': 4_000},
        {'version': true, 'milliseconds': 4_000},
        {'version': 2, 'milliseconds': 4_000},
        {'version': null, 'milliseconds': 4_000},
        {'version': 1, 'milliseconds': null},
        {'version': 1, 'milliseconds': '4000'},
        {'version': 1, 'milliseconds': 4_000.0},
        {'version': 1, 'milliseconds': true},
        {'version': 1, 'milliseconds': -1},
        {'version': 1, 'milliseconds': 0},
        {'version': 1, 'milliseconds': 3_999},
        {'version': 1, 'milliseconds': 0x80000000},
      ]) {
        messenger.setMockMethodCallHandler(
          PlatformCapabilityClient.channel,
          (_) async => reply,
        );
        await expectLater(
          client.recommendedDuration(),
          throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              'invalid_toast_timing',
            ),
          ),
          reason: 'Malformed reply: $reply',
        );
      }
    },
  );

  test('Android converts platform and missing-plugin failures', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final failure in [
      PlatformException(code: 'toast_timing_unavailable'),
      PlatformException(code: 'invalid_argument'),
      MissingPluginException(),
    ]) {
      messenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        (_) async => throw failure,
      );
      await expectLater(
        client.recommendedDuration(),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'toast_timing_unavailable',
          ),
        ),
      );
    }
  });
}
