import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/native_outcome.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/credential_admission_failure.dart';

enum PhraseOutcome { closed, cancelled }

abstract interface class PhraseViewClient {
  Future<PhraseOutcome> launch(String id);
  Future<void> cancel(String id);
}

/// Only a correlation id and terminal status cross this channel. Words and
/// native custody handles never enter Flutter or the companion protocol.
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

  Future<Map<String, dynamic>?> _awaitTerminal(String id) async {
    const codec = StandardMethodCodec();
    final packet = codec.encodeMethodCall(
      MethodCall('awaitPhraseViewTerminal', _arguments(id)),
    );
    try {
      final reply = await _channel.binaryMessenger.send(_channel.name, packet);
      if (reply == null ||
          reply.lengthInBytes < 2 ||
          reply.lengthInBytes > credentialEnvelopeLimit) {
        throw const NativeFailure('invalid_phrase_result');
      }
      if (reply.getUint8(0) != 0) throw credentialAdmissionFailure(reply);
      final value = codec.decodeEnvelope(reply);
      if (value is! Map || value.keys.any((key) => key is! String)) {
        throw const NativeFailure('invalid_phrase_result');
      }
      return Map<String, dynamic>.from(value);
    } finally {
      packet.buffer
          .asUint8List(packet.offsetInBytes, packet.lengthInBytes)
          .fillRange(0, packet.lengthInBytes, 0);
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
      if (receipt.outcome == CredentialOutcome.cancelled &&
          receipt.value == null) {
        return PhraseOutcome.cancelled;
      }
      if (receipt.outcome != CredentialOutcome.completed ||
          receipt.value != null) {
        throw const NativeFailure('invalid_phrase_result');
      }
      final value = await _awaitTerminal(id);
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
      const presentationReasons = {
        'vault_phrase_interrupted',
        'vault_screen_capture_active',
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
