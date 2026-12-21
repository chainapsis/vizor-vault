import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/native_outcome.dart';
import '../../../core/native/privacy_event_client.dart';

enum PhraseOutcome { readAuthorized, closed, cancelled }

abstract interface class PhraseViewClient {
  Future<PhraseOutcome> launch(String id);
  Future<void> cancel(String id);
}

/// Only a correlation id and nonsecret authorization cross this purpose API.
/// Display words use the separate one-shot bounded secret-channel decoder.
class PlatformPhraseViewClient implements PhraseViewClient {
  PlatformPhraseViewClient({this.credentialOperations});
  final CredentialOperationRunner? credentialOperations;
  ({String parent, String operation})? _child;
  static const _channel = PlatformCapabilityClient.channel;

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
    String? operation;
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.phrase,
        'launchPhraseView',
        _arguments(id),
        onOperation: (child) {
          operation = child;
          _child = (parent: id, operation: child);
        },
      );
      if (receipt.outcome == CredentialOutcome.cancelled) {
        if (receipt.value != null) {
          final value = credentialPurposeValue(receipt);
          _validate(value, id);
          if (value!['status'] != 'cancelled') {
            throw const NativeFailure('invalid_phrase_result');
          }
        }
        return PhraseOutcome.cancelled;
      }
      if (receipt.outcome != CredentialOutcome.completed) {
        throw const NativeFailure('invalid_phrase_result');
      }
      final value = credentialPurposeValue(receipt);
      _validate(value, id);
      return switch (value!['status']) {
        'readAuthorized' => PhraseOutcome.readAuthorized,
        _ => throw const NativeFailure('invalid_phrase_result'),
      };
    } on NativeFailure {
      rethrow;
    } on MissingPluginException {
      // An unimplemented handler did not admit a native viewing operation.
      throw const NativeFailure('phrase_not_supported');
    } on PlatformException catch (error) {
      const presentationReasons = {
        'vault_phrase_interrupted',
        'vault_screen_capture_active',
        'vault_screenshot_taken',
        'vault_recovery_screenshot_exposure',
      };
      if (presentationReasons.contains(error.code)) {
        throw NativeFailure(error.code);
      }
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.phrase);
    } catch (_) {
      throw const NativeFailure('phrase_unavailable');
    } finally {
      if (_child?.operation == operation) _child = null;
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
      final child = _child;
      if (child != null && child.parent == id) {
        await credentialOperations!.revoke(child.operation);
      }
    } catch (_) {
      throw const NativeFailure('vault_storage');
    }
  }
}
