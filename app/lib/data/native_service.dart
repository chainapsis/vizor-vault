import 'package:flutter/services.dart';

import 'native_support_diagnostic.dart';
import 'retirement_diagnostic.dart';

/// Read-only capability inspection. No custody or authorization method is exposed.
abstract interface class NativeService {
  Future<Map<String, dynamic>> probe();
}

abstract interface class ApplicationSettingsService {
  Future<void> open();
}

class PlatformApplicationSettingsService implements ApplicationSettingsService {
  const PlatformApplicationSettingsService();

  @override
  Future<void> open() async {
    try {
      await PlatformNativeService.channel.invokeMethod<void>(
        'openApplicationSettings',
        const {'version': 1},
      );
    } catch (_) {
      throw const NativeFailure('application_settings_unavailable');
    }
  }
}

class NativeFailure implements Exception {
  const NativeFailure(this.code, {this.diagnostic, this.retirementDiagnostic});
  final String code;
  final NativeSupportDiagnostic? diagnostic;
  final RetirementDiagnostic? retirementDiagnostic;
}

class PlatformNativeService implements NativeService {
  static const channel = MethodChannel('com.keplr.vizor.vault/native');

  @override
  Future<Map<String, dynamic>> probe() async {
    try {
      final result = await channel.invokeMapMethod<String, dynamic>(
        'probeCapabilities',
      );
      if (result == null || result['physicalValidation'] != false) {
        throw const NativeFailure('invalid_probe_response');
      }
      return result;
    } catch (_) {
      throw const NativeFailure('probe_unavailable');
    }
  }
}

String hexBytes(Uint8List bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
