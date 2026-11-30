import 'package:flutter/services.dart';

import 'native_service.dart';

final class OneTimeAddressVerificationPreference {
  const OneTimeAddressVerificationPreference({required this.enabled});

  final bool enabled;
}

abstract interface class OneTimeAddressVerificationService {
  Future<OneTimeAddressVerificationPreference> read();
  Future<OneTimeAddressVerificationPreference> set({required bool enabled});
}

/// Native policy is authoritative. Dart only presents the exact native value.
final class PlatformOneTimeAddressVerificationService
    implements OneTimeAddressVerificationService {
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');

  @override
  Future<OneTimeAddressVerificationPreference> read() async => _parse(
    await _invoke('oneTimeAddressVerificationRead', const {'version': 1}),
  );

  @override
  Future<OneTimeAddressVerificationPreference> set({
    required bool enabled,
  }) async => _parse(
    await _invoke('oneTimeAddressVerificationSet', {
      'version': 1,
      'enabled': enabled,
    }),
  );

  OneTimeAddressVerificationPreference _parse(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        value['version'] != 1 ||
        value['version'] is! int ||
        value['enabled'] is! bool ||
        !value.keys.every(const {'version', 'enabled'}.contains)) {
      throw const NativeFailure(
        'one_time_address_verification_setting_unavailable',
      );
    }
    return OneTimeAddressVerificationPreference(
      enabled: value['enabled'] as bool,
    );
  }

  Future<Object?> _invoke(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (_) {
      throw const NativeFailure(
        'one_time_address_verification_setting_unavailable',
      );
    }
  }
}
