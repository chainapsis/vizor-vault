import '../../../core/native/native_client.dart';

enum ScreenLockAdvice { set, notSet, unknown }

/// Public device configuration advice; never a capability or custody decision.
abstract interface class ScreenLockAdviceClient {
  Future<ScreenLockAdvice> read();
}

final class PlatformScreenLockAdviceClient implements ScreenLockAdviceClient {
  const PlatformScreenLockAdviceClient();
  @override
  Future<ScreenLockAdvice> read() async {
    try {
      final reply = await PlatformCapabilityClient.channel
          .invokeMethod<Object?>('readScreenLockAdvice', const {'version': 1});
      if (reply is! Map ||
          reply.length != 2 ||
          reply['version'] is! int ||
          reply['version'] != 1 ||
          !reply.containsKey('state')) {
        return ScreenLockAdvice.unknown;
      }
      return switch (reply['state']) {
        'set' => ScreenLockAdvice.set,
        'notSet' => ScreenLockAdvice.notSet,
        _ => ScreenLockAdvice.unknown,
      };
    } catch (_) {
      return ScreenLockAdvice.unknown;
    }
  }
}
