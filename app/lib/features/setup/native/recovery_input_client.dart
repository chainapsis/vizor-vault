import 'package:flutter/services.dart';

import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/secret_channel_exchange.dart';
import '../../../core/native/secret_payload.dart';
import 'recovery_client.dart';

/// Exact native setup correlation; the operation distinguishes replacement inputs.
final class RecoveryInputBinding {
  const RecoveryInputBinding(
    this.id,
    this.generation,
    this.revision,
    this.operation,
  );
  factory RecoveryInputBinding.forFrame(SetupFlowSnapshot frame) =>
      RecoveryInputBinding(
        frame.id,
        frame.generation,
        frame.revision!,
        newPrivateOperationId(),
      );
  final String id, operation;
  final int generation, revision;
  Map<String, Object> get fields => {
    'version': 1,
    'id': id,
    'generation': generation,
    'revision': revision,
    'operation': operation,
  };
}

enum RecoveryInputSubmit { accepted, invalidWords }

abstract interface class RecoveryInputClient {
  Future<CredentialToken> begin(RecoveryInputBinding binding);

  /// Borrows [token] and [payload] for one synchronous encode. The caller keeps
  /// both until the reply, then erases them or, after a transient-cover
  /// `vault_inactive` refusal, returns them to the same input owner.
  Future<RecoveryInputSubmit> submit(
    RecoveryInputBinding binding,
    CredentialToken token,
    RecoveryWordsPayload payload,
  );
  Future<void> cancel(RecoveryInputBinding binding);
}

final class PlatformRecoveryInputClient implements RecoveryInputClient {
  PlatformRecoveryInputClient({BinaryMessenger? messenger})
    : _messenger = messenger ?? ServicesBinding.instance.defaultBinaryMessenger;
  final BinaryMessenger _messenger;
  static const _codec = StandardMethodCodec();

  Map _reply(ByteData packet, RecoveryInputBinding binding) {
    final value = _codec.decodeEnvelope(packet);
    if (value is! Map ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != binding.id ||
        value['generation'] != binding.generation ||
        value['revision'] != binding.revision ||
        value['operation'] != binding.operation) {
      throw const NativeFailure('vault_storage');
    }
    if (value['status'] == 'failed') {
      if (!credentialKeys(value, {...binding.fields.keys, 'status', 'code'}) ||
          !const {
            'vault_busy',
            'vault_inactive',
            'vault_invalid_input',
            'vault_cancelled',
            'vault_expired',
            'vault_denied',
            'vault_unavailable',
            'vault_storage',
          }.contains(value['code'])) {
        throw const NativeFailure('vault_storage');
      }
    }
    return value;
  }

  Future<T> _exchange<T>(
    ByteData packet,
    RecoveryInputBinding binding,
    T Function(Map) decode,
  ) async {
    try {
      final result = await exchangeSecretChannel<(T?, NativeFailure?)>(
        _messenger,
        packet,
        (packet) {
          final value = _reply(packet, binding);
          if (value['status'] == 'failed') {
            return (null, NativeFailure(value['code'] as String));
          }
          return (decode(value), null);
        },
        disposed: () => false,
        wipeReply: true,
      );
      if (result.$2 != null) throw result.$2!;
      return result.$1 as T;
    } on CredentialFailure {
      // Any unknown delivery or decoding result cannot establish owner cleanup.
      throw const NativeFailure('vault_storage');
    }
  }

  @override
  Future<CredentialToken> begin(RecoveryInputBinding binding) => _exchange(
    _codec.encodeMethodCall(MethodCall('recoveryInput.begin', binding.fields)),
    binding,
    (value) {
      if (!credentialKeys(value, {...binding.fields.keys, 'status', 'token'}) ||
          value['status'] != 'input') {
        throw const NativeFailure('vault_storage');
      }
      // Adopt inside decode: the shared exchange wipes the reply copy on return.
      final token = CredentialToken.parse(value['token']);
      if (token == null) throw const NativeFailure('vault_storage');
      return token;
    },
  );

  @override
  Future<RecoveryInputSubmit> submit(
    RecoveryInputBinding binding,
    CredentialToken token,
    RecoveryWordsPayload payload,
  ) async {
    // The codec copies both values into the packet, which the exchange wipes.
    final packet = token.borrow(
      (capability) => payload.borrow(
        (indices) => _codec.encodeMethodCall(
          MethodCall('recoveryInput.submit', {
            ...binding.fields,
            'token': capability,
            'indices': indices,
          }),
        ),
      ),
    );
    return _exchange(packet, binding, (value) {
      if (!credentialKeys(value, {...binding.fields.keys, 'status'})) {
        throw const NativeFailure('vault_storage');
      }
      return switch (value['status']) {
        'accepted' => RecoveryInputSubmit.accepted,
        'invalidWords' => RecoveryInputSubmit.invalidWords,
        _ => throw const NativeFailure('vault_storage'),
      };
    });
  }

  @override
  Future<void> cancel(RecoveryInputBinding binding) => _exchange(
    _codec.encodeMethodCall(MethodCall('recoveryInput.cancel', binding.fields)),
    binding,
    (value) {
      if (!credentialKeys(value, {...binding.fields.keys, 'status'}) ||
          !const {'closed', 'absent'}.contains(value['status'])) {
        throw const NativeFailure('vault_storage');
      }
    },
  );
}
