import 'package:flutter/services.dart';

import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/secret_channel_exchange.dart';
import '../../../core/native/secret_payload.dart';

enum RecoveryCheckOutcome { matched, mismatch, invalidWords }

abstract interface class RecoveryCheckClient {
  /// Borrows [payload] for one synchronous encode. The caller retains ownership
  /// and erases [payload] once the reply settles or the screen retires.
  Future<RecoveryCheckOutcome> verify(RecoveryWordsPayload payload);
}

final class PlatformRecoveryCheckClient implements RecoveryCheckClient {
  PlatformRecoveryCheckClient({BinaryMessenger? messenger})
    : _messenger = messenger ?? ServicesBinding.instance.defaultBinaryMessenger;

  final BinaryMessenger _messenger;
  static const _codec = StandardMethodCodec();

  @override
  Future<RecoveryCheckOutcome> verify(RecoveryWordsPayload payload) async {
    final operation = newPrivateOperationId();
    // The codec copies the 48 word-index bytes into the packet, which the
    // shared exchange wipes synchronously after delivery.
    final packet = payload.borrow(
      (indices) => _codec.encodeMethodCall(
        MethodCall('recoveryCheck.verify', {
          'version': 1,
          'operation': operation,
          'indices': indices,
        }),
      ),
    );
    try {
      final result =
          await exchangeSecretChannel<(RecoveryCheckOutcome?, NativeFailure?)>(
            _messenger,
            packet,
            (replyPacket) {
              final value = _codec.decodeEnvelope(replyPacket);
              if (value is! Map ||
                  value['version'] is! int ||
                  value['version'] != 1 ||
                  value['operation'] != operation) {
                throw const NativeFailure('vault_storage');
              }
              if (value['status'] == 'failed') {
                if (!credentialKeys(value, const {
                      'version',
                      'operation',
                      'status',
                      'code',
                    }) ||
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
                return (null, NativeFailure(value['code'] as String));
              }
              if (!credentialKeys(value, const {
                'version',
                'operation',
                'status',
              })) {
                throw const NativeFailure('vault_storage');
              }
              return switch (value['status']) {
                'matched' => (RecoveryCheckOutcome.matched, null),
                'mismatch' => (RecoveryCheckOutcome.mismatch, null),
                'invalidWords' => (RecoveryCheckOutcome.invalidWords, null),
                _ => throw const NativeFailure('vault_storage'),
              };
            },
            disposed: () => false,
            wipeReply: true,
          );
      if (result.$2 != null) throw result.$2!;
      return result.$1!;
    } on CredentialFailure {
      throw const NativeFailure('vault_storage');
    }
  }
}
