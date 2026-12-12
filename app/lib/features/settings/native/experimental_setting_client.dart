import 'package:flutter/services.dart' show PlatformException;

import '../../../core/native/native_client.dart';

final class ExperimentalPreference {
  const ExperimentalPreference({required this.enabled});

  final bool enabled;
}

/// Only a native read reporting this setting's latched OFF state can authorize
/// a repair. Transport errors and malformed replies provide no such evidence.
final class ExperimentalSettingNeedsRepair extends NativeFailure {
  const ExperimentalSettingNeedsRepair._(super.code);
}

abstract interface class ExperimentalSettingClient {
  Future<ExperimentalPreference> read();
  Future<ExperimentalPreference> set({required bool enabled});
}

/// Native policy is authoritative. Dart only presents the exact native value.
final class PlatformExperimentalSettingClient
    implements ExperimentalSettingClient {
  const PlatformExperimentalSettingClient.oneTimeAddressVerification()
    : _read = 'oneTimeAddressVerificationRead',
      _set = 'oneTimeAddressVerificationSet',
      _unavailable = 'one_time_address_verification_setting_unavailable';

  const PlatformExperimentalSettingClient.pqTransparentSigning()
    : _read = 'pqTransparentSigningRead',
      _set = 'pqTransparentSigningSet',
      _unavailable = 'pq_transparent_signing_setting_unavailable';

  final String _read, _set, _unavailable;
  static const _channel = PlatformCapabilityClient.channel;

  @override
  Future<ExperimentalPreference> read() async =>
      _parse(await _invoke(_read, const {'version': 1}));

  @override
  Future<ExperimentalPreference> set({required bool enabled}) async =>
      _parse(await _invoke(_set, {'version': 1, 'enabled': enabled}));

  ExperimentalPreference _parse(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        value['version'] != 1 ||
        value['version'] is! int ||
        value['enabled'] is! bool ||
        !value.keys.every(const {'version', 'enabled'}.contains)) {
      throw NativeFailure(_unavailable);
    }
    return ExperimentalPreference(enabled: value['enabled'] as bool);
  }

  Future<Object?> _invoke(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (error) {
      if (method == _read &&
          error is PlatformException &&
          error.code == _unavailable) {
        throw ExperimentalSettingNeedsRepair._(_unavailable);
      }
      throw NativeFailure(_unavailable);
    }
  }
}
