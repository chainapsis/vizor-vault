import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_support_diagnostic.dart';
import 'retirement_diagnostic.dart';

/// Non-secret commands only. No custody or authorization method is exposed.
abstract interface class NativeService {
  Future<Map<String, dynamic>> call(Map<String, dynamic> command);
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
  static const channel = MethodChannel('com.chainapsis.seal/native');
  Future<void> _tail = Future<void>.value();

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) {
    final result = Completer<Map<String, dynamic>>();
    // Preserve reset/open ordering across asynchronous lifecycle callbacks.
    _tail = _tail.then((_) async {
      try {
        final payload = Uint8List.fromList(utf8.encode(jsonEncode(command)));
        if (payload.length > 256 * 1024) {
          throw const NativeFailure('request_too_large');
        }
        final bytes = await channel.invokeMethod<Uint8List>(
          'nativeCall',
          payload,
        );
        if (bytes == null || bytes.length > 128 * 1024) {
          throw const NativeFailure('invalid_native_response');
        }
        final response = jsonDecode(utf8.decode(bytes));
        if (response is! Map<String, dynamic>) {
          throw const NativeFailure('invalid_native_response');
        }
        if (response['ok'] != true) {
          throw NativeFailure(response['error'] as String? ?? 'native_error');
        }
        result.complete(response);
      } catch (error) {
        result.completeError(
          error is NativeFailure
              ? error
              : const NativeFailure('native_unavailable'),
        );
      }
    });
    return result.future;
  }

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
