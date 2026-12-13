import '../../../core/wallet/wallet_context.dart';
import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';

import 'dart:convert';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/native_outcome.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/qr/qr_frame.dart';
import '../../../core/qr/qr_lifetime.dart';
import '../../../core/wallet/signer_network_client.dart';

/// Private viewing data, never a spending key. Only mutable owned module copies
/// are erased; garbage-collected strings/engine copies have no erasure guarantee.
class AccountDisplay {
  AccountDisplay._(
    this.frames,
    this.coarserFrames,
    this.lifetime, {
    this.receiveAddress,
    this.quantumSafe = false,
    this.carriesQuantumStorage = false,
  });
  final String? receiveAddress;

  /// The Testnet Bonsai address of post-quantum key 0, not a shielded one.
  final bool quantumSafe;

  /// The account QR also carries the account's Quantum storage keys, as native
  /// code reported from the QR it encoded.
  final bool carriesQuantumStorage;
  final List<QrFrame> frames;
  final List<List<QrFrame>> coarserFrames;
  final QrLifetime lifetime;
  int get frameCount => frames.length;
  bool _closed = false;
  bool get isClosed => _closed;

  factory AccountDisplay.fromReply(
    Map<String, dynamic>? value, {
    required String id,
    bool receiveAddress = false,
    bool quantumSafe = false,
  }) {
    final raw = value?['display'];
    if (value == null ||
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'id', 'display', 'lifetime'}.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        raw is! Uint8List ||
        raw.isEmpty ||
        raw.length > 96 * 1024) {
      throw const NativeFailure('invalid_account_display');
    }
    // Engine-owned typed data can be read-only. Erase only our bounded copy;
    // platform codec and garbage-collected strings have no erasure guarantee.
    final payload = Uint8List.fromList(raw);
    try {
      final decoded = jsonDecode(utf8.decode(payload));
      if (decoded is! Map<String, dynamic>) {
        throw const NativeFailure('invalid_account_display');
      }
      final lifetime = QrLifetime.fromNative(value['lifetime']);
      return quantumSafe
          ? AccountDisplay.fromQuantumSafeAddress(decoded, lifetime: lifetime)
          : receiveAddress
          ? AccountDisplay.fromReceiveAddress(decoded, lifetime: lifetime)
          : AccountDisplay.fromNative(decoded, lifetime: lifetime);
    } catch (_) {
      throw const NativeFailure('invalid_account_display');
    } finally {
      payload.fillRange(0, payload.length, 0);
    }
  }

  factory AccountDisplay.fromReceiveAddress(
    Map<String, dynamic> source, {
    required QrLifetime lifetime,
  }) {
    const keys = {'ok', 'kind', 'network', 'address', 'frame'};
    final address = source['address'];
    final prefix = kSignerNetwork == 'mainnet' ? 'u1' : 'utest1';
    if (source.length != keys.length ||
        !keys.every(source.containsKey) ||
        source['ok'] != true ||
        source['kind'] != 'receiveAddress' ||
        source['network'] != kSignerNetwork ||
        address is! String ||
        address.length > 128 ||
        !address.startsWith(prefix) ||
        !RegExp(r'^[023456789acdefghjklmnpqrstuvwxyz]+$')
            .hasMatch(address.substring(prefix.length))) {
      throw const NativeFailure('invalid_account_display');
    }
    return AccountDisplay._(
      List.unmodifiable([QrFrame.fromNative(source['frame'])]),
      const [],
      lifetime,
      receiveAddress: address,
    );
  }

  /// Quantum-Safe signing exists only on Testnet, so only `tutest1` is valid.
  factory AccountDisplay.fromQuantumSafeAddress(
    Map<String, dynamic> source, {
    required QrLifetime lifetime,
  }) {
    const keys = {'ok', 'kind', 'network', 'address', 'frame'};
    const prefix = 'tutest1';
    final address = source['address'];
    if (kSignerNetwork != 'testnet' ||
        source.length != keys.length ||
        !keys.every(source.containsKey) ||
        source['ok'] != true ||
        source['kind'] != 'pqReceiveAddress' ||
        source['network'] != 'testnet' ||
        address is! String ||
        address.length > 128 ||
        !address.startsWith(prefix) ||
        !RegExp(r'^[023456789acdefghjklmnpqrstuvwxyz]+$')
            .hasMatch(address.substring(prefix.length))) {
      throw const NativeFailure('invalid_account_display');
    }
    return AccountDisplay._(
      List.unmodifiable([QrFrame.fromNative(source['frame'])]),
      const [],
      lifetime,
      receiveAddress: address,
      quantumSafe: true,
    );
  }

  factory AccountDisplay.fromNative(
    Map<String, dynamic> source, {
    required QrLifetime lifetime,
  }) {
    final frames = <QrFrame>[];
    final coarser = <List<QrFrame>>[];
    try {
      const keys = {
        'ok',
        'kind',
        'protocolVersion',
        'network',
        'accountIndex',
        'frames',
      };
      final rawFrames = source['frames'];
      final rawCoarser = source['coarserFrames'];
      // Present, and true, only when the QR carries Quantum storage keys.
      final quantumStorage = source.containsKey('quantumStorage');
      if (!keys.every(source.containsKey) ||
          source.keys.any(
            (key) =>
                !keys.contains(key) &&
                key != 'coarserFrames' &&
                key != 'quantumStorage',
          ) ||
          (quantumStorage &&
              (source['quantumStorage'] != true ||
                  kSignerNetwork != 'testnet')) ||
          source['ok'] != true ||
          source['kind'] != 'account' ||
          source['protocolVersion'] is! int ||
          source['protocolVersion'] != 2 ||
          source['network'] != kSignerNetwork ||
          source['accountIndex'] is! int ||
          source['accountIndex'] != 0 ||
          rawFrames is! List ||
          rawFrames.length != 2 ||
          rawCoarser is! List ||
          rawCoarser.length != 2) {
        throw const NativeFailure('invalid_account_display');
      }
      for (final value in rawFrames) {
        frames.add(QrFrame.fromNative(value));
      }
      for (var level = 0; level < rawCoarser.length; level++) {
        final values = rawCoarser[level];
        if (values is! List || values.length != (4 << level)) {
          throw const NativeFailure('invalid_account_display');
        }
        final levelFrames = <QrFrame>[];
        coarser.add(levelFrames);
        for (final value in values) {
          levelFrames.add(QrFrame.fromNative(value));
        }
      }
      return AccountDisplay._(
        List.unmodifiable(frames),
        List.unmodifiable(
          coarser.map((value) => List<QrFrame>.unmodifiable(value)),
        ),
        lifetime,
        carriesQuantumStorage: quantumStorage,
      );
    } catch (_) {
      for (final level in [frames, ...coarser]) {
        for (final frame in level) {
          frame.close();
        }
      }
      throw const NativeFailure('invalid_account_display');
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final level in [frames, ...coarserFrames]) {
      for (final frame in level) {
        frame.close();
      }
    }
  }
}

abstract interface class AccountClient {
  Stream<String> get privacyRevocations;
  Future<AccountDisplay> reveal(String id);
  Future<void> cancel(String id);
}

abstract interface class ReceiveAddressAccountClient implements AccountClient {
  Future<AccountDisplay> revealReceiveAddress(String id);
}

/// Derives the address from the seed, so every call asks for the credential.
abstract interface class QuantumSafeAddressAccountClient
    implements ReceiveAddressAccountClient {
  Future<AccountDisplay> revealQuantumSafeAddress(String id);
}

/// The account QR with Quantum storage keys. The keys come from the seed, so
/// every call is a fresh protected read.
abstract interface class QuantumStorageAccountClient implements AccountClient {
  Future<AccountDisplay> revealQuantumSafeAccount(String id);
}

class PlatformAccountClient
    implements QuantumSafeAddressAccountClient, QuantumStorageAccountClient {
  final WalletContextIdentity? Function() selectedContext;
  static const _channel = PlatformCapabilityClient.channel;
  final PlatformPrivacyEventClient _privacy;
  final CredentialOperationRunner? credentialOperations;
  PlatformAccountClient({
    this.credentialOperations,
    required this.selectedContext,
  }) : _privacy = PlatformPrivacyEventClient.instance;
  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.account);

  @override
  Future<AccountDisplay> reveal(String id) =>
      _reveal(id, receiveAddress: false);

  @override
  Future<AccountDisplay> revealReceiveAddress(String id) =>
      _reveal(id, receiveAddress: true);

  @override
  Future<AccountDisplay> revealQuantumSafeAddress(String id) =>
      _reveal(id, receiveAddress: true, quantumSafe: true);

  @override
  Future<AccountDisplay> revealQuantumSafeAccount(String id) =>
      _reveal(id, receiveAddress: false, quantumStorage: true);

  Future<AccountDisplay> _reveal(
    String id, {
    required bool receiveAddress,
    bool quantumSafe = false,
    bool quantumStorage = false,
  }) async {
    final context = WalletContextCall(selectedContext);
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        quantumSafe
            ? CredentialFlow.quantumSafeAddress
            : CredentialFlow.account,
        quantumSafe
            ? 'revealQuantumSafeAddress'
            : receiveAddress
            ? 'revealReceiveAddress'
            : quantumStorage
            ? 'revealQuantumSafeAccount'
            : 'revealAccount',
        context.arguments({'version': 1, 'id': id}),
      );
      final value = receipt.value != null
          ? credentialPurposeValue(receipt)
          : receipt.outcome == CredentialOutcome.completed
          ? await _channel.invokeMapMethod<String, dynamic>(
              'readAccountReveal',
              context.arguments({'version': 1, 'id': id}),
            )
          : throw const NativeFailure('vault_cancelled');
      final display = AccountDisplay.fromReply(
        context.unwrap(value),
        id: id,
        receiveAddress: receiveAddress,
        quantumSafe: quantumSafe,
      );
      // Each path accepts only its own kind of account QR.
      if (display.carriesQuantumStorage != quantumStorage) {
        display.close();
        throw const NativeFailure('invalid_account_display');
      }
      return display;
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.account);
    } catch (_) {
      throw const NativeFailure('account_unavailable');
    }
  }

  @override
  Future<void> cancel(String id) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'cancelAccountReveal',
        {'version': 1, 'id': id},
      );
      if (value == null ||
          value.length != 2 ||
          value['version'] is! int ||
          value['version'] != 1 ||
          !const {'closed', 'absent'}.contains(value['status'])) {
        throw const NativeFailure('account_cleanup');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.account);
    } catch (_) {
      throw const NativeFailure('account_cleanup');
    }
  }
}
