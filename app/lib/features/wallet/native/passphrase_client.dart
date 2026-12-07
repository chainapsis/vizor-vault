import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/secret_channel_exchange.dart';
import '../../../core/native/secret_payload.dart';
import '../state/extra_word_route_controller.dart';
import 'extra_word_contract.dart';

enum PassphraseOutcome { opened, cancelled }

enum WalletContextKind { unavailable, base, passphrase }

abstract interface class PassphraseClient {
  Future<PassphraseOutcome> launch(String id);
  Future<void> cancel(String id);
  Future<void> close(String id);
  Future<WalletContextKind> context();
}

/// Flutter owns transient extra-word input and adopts one-use capabilities.
/// Native/Rust retain normalization, authentication and context selection.
final class PlatformPassphraseClient
    implements PassphraseClient, ExtraWordInputClient {
  PlatformPassphraseClient(this.presentation, {BinaryMessenger? messenger})
    : _messenger = messenger ?? ServicesBinding.instance.defaultBinaryMessenger;
  final ExtraWordRouteController presentation;
  final BinaryMessenger _messenger;
  static const _codec = StandardMethodCodec();
  static const _channel = PlatformCapabilityClient.channel;

  Map<String, Object> _arguments(String id) {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_passphrase_id');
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
      throw const NativeFailure('invalid_passphrase_result');
    }
  }

  @override
  Future<PassphraseOutcome> launch(String id) async {
    _arguments(id);
    return await presentation.run(id, this)
        ? PassphraseOutcome.opened
        : PassphraseOutcome.cancelled;
  }

  Future<T> _secret<T>(
    ByteData packet,
    String id,
    T Function(Map) adopt,
  ) async {
    final outcome = await exchangeSecretChannel<(T?, NativeFailure?)>(
      _messenger,
      packet,
      (reply) {
        final value = _codec.decodeEnvelope(reply);
        try {
          return (adopt(_validateSecret(value, id)), null);
        } on NativeFailure catch (failure) {
          // Preserve only a closed failure code beyond the borrowed packet.
          return (null, failure);
        } finally {
          final token = value is Map ? value['token'] : null;
          if (token is Uint8List) token.fillRange(0, token.length, 0);
        }
      },
      disposed: () => false,
      wipeReply: true,
    );
    if (outcome.$2 != null) throw outcome.$2!;
    return outcome.$1 as T;
  }

  Map _validateSecret(Object? value, String id) {
    if (value is! Map ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id) {
      throw const NativeFailure('vault_storage');
    }
    if (value['status'] == 'failed') {
      if (!credentialKeys(value, {'version', 'id', 'status', 'code'}) ||
          !const {
            'vault_busy',
            'vault_inactive',
            'vault_cancelled',
            'vault_expired',
            'vault_denied',
            'vault_unavailable',
            'vault_storage',
          }.contains(value['code'])) {
        throw const NativeFailure('vault_storage');
      }
      throw NativeFailure(value['code'] as String);
    }
    return value;
  }

  Future<T> _call<T>(String method, String id, T Function(Map) adopt) =>
      _secret(
        _codec.encodeMethodCall(MethodCall(method, _arguments(id))),
        id,
        adopt,
      );

  ExtraWordInput _input(Map value) {
    try {
      if (!credentialKeys(value, {
            'version',
            'id',
            'status',
            'token',
            'feedback',
          }) ||
          value['status'] != 'input') {
        throw const NativeFailure('vault_storage');
      }
      final token = CredentialToken.parse(value['token']);
      final feedback = ExtraWordFeedback.values
          .where((v) => v.name == value['feedback'])
          .firstOrNull;
      if (token == null || feedback == null) {
        token?.dispose();
        throw const NativeFailure('vault_storage');
      }
      return ExtraWordInput(token, feedback);
    } finally {
      final borrowed = value['token'];
      if (borrowed is Uint8List) borrowed.fillRange(0, borrowed.length, 0);
    }
  }

  @override
  Future<ExtraWordInput> begin(String id) async =>
      _call('extraWord.begin', id, _input);

  @override
  Future<ExtraWordInput?> submit(
    String id,
    CredentialToken token,
    ExtraWordPayload payload,
  ) async {
    ByteData packet;
    Uint8List? capability;
    try {
      capability = token.take();
      packet = payload.encodeOnce(
        (first, confirmation) => _codec.encodeMethodCall(
          MethodCall('extraWord.submit', {
            ..._arguments(id),
            'token': capability,
            'primary': first,
            'confirmation': confirmation,
          }),
        ),
      );
    } finally {
      payload.dispose();
      capability?.fillRange(0, capability.length, 0);
    }
    return _secret(packet, id, (value) {
      if (credentialKeys(value, {'version', 'id', 'status'}) &&
          value['status'] == 'accepted') {
        return null;
      }
      return _input(value);
    });
  }

  @override
  Future<bool> awaitOpened(String id) async {
    return _call('extraWord.await', id, (value) {
      if (!credentialKeys(value, {'version', 'id', 'status'}) ||
          !const {'opened', 'cancelled'}.contains(value['status'])) {
        throw const NativeFailure('vault_storage');
      }
      return value['status'] == 'opened';
    });
  }

  @override
  Future<void> cancelInput(String id) async {
    await _call('extraWord.cancel', id, (value) {
      if (!credentialKeys(value, {'version', 'id', 'status'}) ||
          !const {'closed', 'absent'}.contains(value['status'])) {
        throw const NativeFailure('vault_storage');
      }
      return true;
    });
  }

  Future<void> _retire(String method, String id) async {
    final arguments = _arguments(id);
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        method,
        arguments,
      );
      _validate(value, id);
      if (!const {'closed', 'absent'}.contains(value!['status'])) {
        throw const NativeFailure('invalid_passphrase_result');
      }
    } catch (_) {
      // An ambiguous reply cannot prove native cleanup completed.
      throw const NativeFailure('vault_storage');
    }
  }

  @override
  Future<void> cancel(String id) => cancelInput(id);

  @override
  Future<void> close(String id) => _retire('closePassphraseWallet', id);

  @override
  Future<WalletContextKind> context() async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'passphraseWalletStatus',
        const {'version': 1},
      );
      if (value == null ||
          value.length != 2 ||
          !value.keys.every(const {'version', 'kind'}.contains) ||
          value['version'] is! int ||
          value['version'] != 1) {
        throw const NativeFailure('invalid_passphrase_result');
      }
      return switch (value['kind']) {
        'base' => WalletContextKind.base,
        'passphrase' => WalletContextKind.passphrase,
        'unavailable' => WalletContextKind.unavailable,
        _ => throw const NativeFailure('invalid_passphrase_result'),
      };
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NativeFailure('passphrase_unavailable');
    }
  }
}
