import '../../../core/native/native_client.dart';

enum AutoLockDelay {
  immediately(0),
  thirtySeconds(30),
  oneMinute(60);

  const AutoLockDelay(this.seconds);
  final int seconds;
}

abstract interface class AutoLockClient {
  Future<AutoLockDelay> read();
  Future<AutoLockDelay> set(AutoLockDelay delay);
}

/// Native persistence, deadlines and observed device lock remain authoritative.
final class PlatformAutoLockClient implements AutoLockClient {
  static const _channel = PlatformCapabilityClient.channel;

  @override
  Future<AutoLockDelay> read() async =>
      _parse(await _invoke('autoLockRead', const {'version': 1}));

  @override
  Future<AutoLockDelay> set(AutoLockDelay delay) async {
    final observed = _parse(
      await _invoke('autoLockSet', {
        'version': 1,
        'delaySeconds': delay.seconds,
      }),
    );
    if (observed != delay) throw const NativeFailure('auto_lock_unavailable');
    return observed;
  }

  AutoLockDelay _parse(Object? reply) {
    if (reply is Map &&
        reply.length == 2 &&
        reply.keys.every(const {'version', 'delaySeconds'}.contains) &&
        reply['version'] is int &&
        reply['version'] == 1 &&
        reply['delaySeconds'] is int) {
      for (final delay in AutoLockDelay.values) {
        if (reply['delaySeconds'] == delay.seconds) return delay;
      }
    }
    throw const NativeFailure('auto_lock_unavailable');
  }

  Future<Object?> _invoke(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (_) {
      throw const NativeFailure('auto_lock_unavailable');
    }
  }
}
