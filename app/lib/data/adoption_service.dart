import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_service.dart';
import 'privacy_events.dart';

abstract interface class AdoptionService {
  bool get isSupported;
  Future<void> launch(String id);
  Future<void> cancel(String id);
}

/// iOS owns the disclosure, final consent, authentication, and storage commit.
/// Dart sends only an opaque operation id and observes the terminal status.
class PlatformAdoptionService implements AdoptionService {
  static const _channel = MethodChannel('com.chainapsis.seal/native');

  @override
  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Map<String, Object> _arguments(String id) {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_adoption_id');
    }
    return {'version': 1, 'id': id};
  }

  Map<String, dynamic> _validate(Map<String, dynamic>? value, String id) {
    if (value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'status'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        value['status'] is! String) {
      throw const NativeFailure('invalid_adoption_result');
    }
    return value;
  }

  @override
  Future<void> launch(String id) async {
    if (!isSupported) throw const NativeFailure('adoption_not_supported');
    try {
      final value = _validate(
        await _channel.invokeMapMethod<String, dynamic>(
          'adoptVaultNetwork',
          _arguments(id),
        ),
        id,
      );
      if (value['status'] != 'adopted') {
        throw const NativeFailure('invalid_adoption_result');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailure(error.code);
    } catch (_) {
      throw const NativeFailure('adoption_unavailable');
    }
  }

  @override
  Future<void> cancel(String id) async {
    if (!isSupported) throw const NativeFailure('adoption_not_supported');
    try {
      final value = _validate(
        await _channel.invokeMapMethod<String, dynamic>(
          'cancelVaultAdoption',
          _arguments(id),
        ),
        id,
      );
      if (!const {'cancelling', 'absent'}.contains(value['status'])) {
        throw const NativeFailure('invalid_adoption_result');
      }
    } catch (_) {
      throw const NativeFailure('adoption_unavailable');
    }
  }
}
