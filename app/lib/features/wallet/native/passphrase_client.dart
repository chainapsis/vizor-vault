import 'package:flutter/services.dart';

import '../../../core/native/native_outcome.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';

enum PassphraseOutcome { opened, cancelled }

enum WalletContextKind { unavailable, base, passphrase }

abstract interface class PassphraseClient {
  Future<PassphraseOutcome> launch(String id);
  Future<void> cancel(String id);
  Future<void> close(String id);
  Future<WalletContextKind> context();
}

/// Flutter receives only correlation IDs, terminal outcomes and the selected
/// context kind. Text entry, normalization, custody and tokens stay native.
final class PlatformPassphraseClient implements PassphraseClient {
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
    final arguments = _arguments(id);
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'launchPassphraseWallet',
        arguments,
      );
      _validate(value, id);
      return switch (value!['status']) {
        'opened' => PassphraseOutcome.opened,
        'cancelled' => PassphraseOutcome.cancelled,
        _ => throw const NativeFailure('invalid_passphrase_result'),
      };
    } on NativeFailure {
      rethrow;
    } on MissingPluginException {
      throw const NativeFailure('passphrase_not_supported');
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.passphrase);
    } catch (_) {
      throw const NativeFailure('passphrase_unavailable');
    }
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
  Future<void> cancel(String id) => _retire('cancelPassphraseWallet', id);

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
