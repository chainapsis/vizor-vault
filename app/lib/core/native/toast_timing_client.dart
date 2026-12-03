import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_client.dart';

const vaultToastDuration = Duration(seconds: 4);

abstract interface class ToastTimingClient {
  Future<Duration> recommendedDuration();
}

/// Accessibility reading time only; never changes a protected owner's budget.
final class PlatformToastTimingClient implements ToastTimingClient {
  const PlatformToastTimingClient();

  @override
  Future<Duration> recommendedDuration() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return vaultToastDuration;
    }
    try {
      final value = await PlatformCapabilityClient.channel
          .invokeMethod<Object?>('recommendedToastTimeout', const {
            'version': 1,
          });
      if (value is! Map ||
          value.length != 2 ||
          !value.keys.every(const {'version', 'milliseconds'}.contains) ||
          value['version'] != 1 ||
          value['version'] is! int ||
          value['milliseconds'] is! int) {
        throw const NativeFailure('invalid_toast_timing');
      }
      final milliseconds = value['milliseconds'] as int;
      if (milliseconds < vaultToastDuration.inMilliseconds ||
          milliseconds > 0x7fffffff) {
        throw const NativeFailure('invalid_toast_timing');
      }
      return Duration(milliseconds: milliseconds);
    } on PlatformException {
      throw const NativeFailure('toast_timing_unavailable');
    } on MissingPluginException {
      throw const NativeFailure('toast_timing_unavailable');
    }
  }
}
