import 'package:flutter/services.dart';

import 'native_service.dart';
import 'native_support_diagnostic.dart';
import 'custody_fault.dart';
import 'privacy_events.dart';

enum PhraseOutcome { closed, cancelled }

abstract interface class PhraseService {
  Future<PhraseOutcome> launch(String id);
  Future<void> cancel(String id);
}

/// Only a correlation id and terminal status cross this channel. Words and
/// native custody handles never enter Flutter or the companion protocol.
class PlatformPhraseService implements PhraseService {
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  static const terminalFailures = {
    'invalid_argument',
    'vault_inactive',
    'vault_busy',
    'vault_cancelled',
    'vault_expired',
    'vault_denied',
    'vault_unavailable',
    'vault_custody_missing',
    'vault_custody_corrupt',
    'vault_storage',
    'vault_native',
  };

  Map<String, Object> _arguments(String id) {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_phrase_id');
    }
    return {'version': 1, 'id': id};
  }

  void _validate(Map<String, dynamic>? value, String id) {
    if (value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'status'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id) {
      throw const NativeFailure('invalid_phrase_result');
    }
  }

  @override
  Future<PhraseOutcome> launch(String id) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'launchPhraseView',
        _arguments(id),
      );
      _validate(value, id);
      return switch (value!['status']) {
        'closed' => PhraseOutcome.closed,
        'cancelled' => PhraseOutcome.cancelled,
        _ => throw const NativeFailure('invalid_phrase_result'),
      };
    } on NativeFailure {
      rethrow;
    } on MissingPluginException {
      // An unimplemented handler did not admit a native viewing operation.
      throw const NativeFailure('phrase_not_supported');
    } on PlatformException catch (error) {
      final diagnostic = NativeSupportDiagnostic.tryParse(error.details);
      throw CustodyFault.fromCode(error.code, diagnostic: diagnostic) ??
          NativeFailure(
            terminalFailures.contains(error.code)
                ? error.code
                : 'phrase_unavailable',
            diagnostic: diagnostic,
          );
    } catch (_) {
      throw const NativeFailure('phrase_unavailable');
    }
  }

  @override
  Future<void> cancel(String id) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'cancelPhraseView',
        _arguments(id),
      );
      _validate(value, id);
      if (!const {'closed', 'absent'}.contains(value!['status'])) {
        throw const NativeFailure('invalid_phrase_result');
      }
    } catch (_) {
      throw const NativeFailure('vault_storage');
    }
  }
}
