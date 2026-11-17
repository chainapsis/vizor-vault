import 'native_service.dart';

enum ScreenLockAdvice { set, notSet, unknown }

/// Public device configuration advice; never a capability or custody decision.
abstract interface class ScreenLockAdviceService {
  Future<ScreenLockAdvice> read();
}

final class PlatformScreenLockAdviceService implements ScreenLockAdviceService {
  const PlatformScreenLockAdviceService();
  @override
  Future<ScreenLockAdvice> read() async {
    try {
      final reply = await PlatformNativeService.channel.invokeMethod<Object?>(
        'readScreenLockAdvice',
        const {'version': 1},
      );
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
