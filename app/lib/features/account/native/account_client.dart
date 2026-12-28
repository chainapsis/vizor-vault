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
import '../../../core/wallet/signer_network_client.dart';

/// Private viewing data, never a spending key. Only mutable owned module copies
/// are erased; garbage-collected strings/engine copies have no erasure guarantee.
class AccountDisplay {
  AccountDisplay._(
    this.frames,
    this.coarserFrames, {
    this.receiveAddress,
    this.postQuantum,
    this.carriesPostQuantumKeys = false,
  });
  final String? receiveAddress;

  /// My address also carries the selected network’s Bonsai address of
  /// post-quantum key 0. It is never a shielded one.
  final QuantumSafeReceiveAddress? postQuantum;

  /// The account QR also carries the account's post-quantum keys, as native
  /// code reported from the QR it encoded.
  final bool carriesPostQuantumKeys;
  final List<QrFrame> frames;
  final List<List<QrFrame>> coarserFrames;
  int get frameCount => frames.length;
  bool _closed = false;
  bool get isClosed => _closed;

  factory AccountDisplay.fromReply(
    Map<String, dynamic>? value, {
    required String id,
    bool receiveAddress = false,
  }) {
    final raw = value?['display'];
    if (value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'display'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        raw is! Uint8List) {
      throw const NativeFailure('invalid_account_display');
    }
    return AccountDisplay.fromNative(raw, receiveAddress: receiveAddress);
  }

  /// The platform owns the incoming buffer. Copy only the packed matrices
  /// which survive this call, and erase them on any parse failure.
  factory AccountDisplay.fromNative(
    Uint8List raw, {
    bool receiveAddress = false,
  }) {
    if (raw.length < 4 || raw.length > 96 * 1024) {
      throw const NativeFailure('invalid_account_display');
    }
    final issued = <QrFrame>[];
    try {
      final length = ByteData.sublistView(raw).getUint32(0);
      var offset = 4 + length;
      if (length == 0 || length > 1024 || offset >= raw.length) {
        throw const NativeFailure('invalid_account_display');
      }
      final source = jsonDecode(
        utf8.decode(Uint8List.sublistView(raw, 4, offset)),
      );
      if (source is! Map<String, dynamic>) {
        throw const NativeFailure('invalid_account_display');
      }
      QrFrame readFrame(Object? size) {
        if (size is! int) throw const NativeFailure('invalid_account_display');
        final end = offset + QrFrame.byteLength(size);
        if (end > raw.length) {
          throw const NativeFailure('invalid_account_display');
        }
        final frame = QrFrame.fromNativeBytes(size, raw.sublist(offset, end));
        issued.add(frame);
        offset = end;
        return frame;
      }

      final display = receiveAddress
          ? AccountDisplay._receive(source, readFrame)
          : AccountDisplay._account(source, readFrame);
      if (offset != raw.length) {
        throw const NativeFailure('invalid_account_display');
      }
      return display;
    } catch (_) {
      for (final frame in issued) {
        frame.close();
      }
      throw const NativeFailure('invalid_account_display');
    }
  }

  factory AccountDisplay._receive(
    Map<String, dynamic> source,
    QrFrame Function(Object?) readFrame,
  ) {
    const keys = {
      'ok',
      'kind',
      'network',
      'address',
      'frameSize',
      'quantumSafe',
    };
    final address = source['address'];
    final postQuantum = source['quantumSafe'];
    final postQuantumAddress = postQuantum is Map<String, dynamic>
        ? postQuantum['address']
        : null;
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
            .hasMatch(address.substring(prefix.length)) ||
        postQuantum is! Map<String, dynamic> ||
        postQuantum.length != 2 ||
        !postQuantum.containsKey('frameSize') ||
        // Rust encodes this address. Dart bounds its length, not its alphabet.
        postQuantumAddress is! String ||
        postQuantumAddress.length < 8 ||
        postQuantumAddress.length > 128) {
      throw const NativeFailure('invalid_account_display');
    }
    return AccountDisplay._(
      List.unmodifiable([readFrame(source['frameSize'])]),
      const [],
      receiveAddress: address,
      postQuantum: QuantumSafeReceiveAddress._(
        postQuantumAddress,
        List.unmodifiable([readFrame(postQuantum['frameSize'])]),
      ),
    );
  }

  factory AccountDisplay._account(
    Map<String, dynamic> source,
    QrFrame Function(Object?) readFrame,
  ) {
    const keys = {
      'ok',
      'kind',
      'protocolVersion',
      'network',
      'accountIndex',
      'frameSizes',
    };
    final rawFrames = source['frameSizes'];
    final rawCoarser = source['coarserFrameSizes'];
    // Present, and true, only when the QR carries post-quantum keys.
    final includePostQuantumKeys = source.containsKey('quantumStorage');
    if (!keys.every(source.containsKey) ||
        source.keys.any(
          (key) =>
              !keys.contains(key) &&
              key != 'coarserFrameSizes' &&
              key != 'quantumStorage',
        ) ||
        (includePostQuantumKeys && source['quantumStorage'] != true) ||
        source['ok'] != true ||
        source['kind'] != 'account' ||
        source['protocolVersion'] is! int ||
        source['protocolVersion'] != 1 ||
        source['network'] != kSignerNetwork ||
        source['accountIndex'] is! int ||
        source['accountIndex'] != 0 ||
        rawFrames is! List ||
        rawFrames.length != 2 ||
        rawCoarser is! List ||
        rawCoarser.length != 2) {
      throw const NativeFailure('invalid_account_display');
    }
    final frames = List<QrFrame>.unmodifiable(rawFrames.map(readFrame));
    final coarser = <List<QrFrame>>[];
    for (var level = 0; level < rawCoarser.length; level++) {
      final values = rawCoarser[level];
      if (values is! List || values.length != (4 << level)) {
        throw const NativeFailure('invalid_account_display');
      }
      coarser.add(List<QrFrame>.unmodifiable(values.map(readFrame)));
    }
    return AccountDisplay._(
      frames,
      List.unmodifiable(coarser),
      carriesPostQuantumKeys: includePostQuantumKeys,
    );
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final level in [frames, ...coarserFrames, ?postQuantum?.frames]) {
      for (final frame in level) {
        frame.close();
      }
    }
  }
}

/// The second address of one My address display, closed with it.
class QuantumSafeReceiveAddress {
  const QuantumSafeReceiveAddress._(this.address, this.frames);
  final String address;
  final List<QrFrame> frames;
}

abstract interface class AccountClient {
  Stream<String> get privacyRevocations;
  Future<AccountDisplay> reveal(String id);
  Future<void> cancel(String id);
}

/// Both receive addresses of the selected viewing identity, in one display and
/// without a new credential.
abstract interface class ReceiveAddressAccountClient implements AccountClient {
  Future<AccountDisplay> revealReceiveAddress(String id);
}

/// The account QR with post-quantum keys. The keys come from the seed, so
/// every call is a fresh protected read.
abstract interface class QuantumStorageAccountClient implements AccountClient {
  Future<AccountDisplay> revealPostQuantumAccount(String id);
}

class PlatformAccountClient
    implements ReceiveAddressAccountClient, QuantumStorageAccountClient {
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
  Future<AccountDisplay> revealPostQuantumAccount(String id) =>
      _reveal(id, receiveAddress: false, includePostQuantumKeys: true);

  Future<AccountDisplay> _reveal(
    String id, {
    required bool receiveAddress,
    bool includePostQuantumKeys = false,
  }) async {
    final context = WalletContextCall(selectedContext);
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.account,
        receiveAddress
            ? 'revealReceiveAddress'
            : includePostQuantumKeys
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
      );
      // Each path accepts only its own kind of account QR.
      if (display.carriesPostQuantumKeys != includePostQuantumKeys) {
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
