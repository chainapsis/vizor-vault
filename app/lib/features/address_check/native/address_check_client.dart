import '../../../core/wallet/wallet_context.dart';
import '../../../core/wallet/hybrid_address.dart';

import 'dart:convert';

import 'package:flutter/services.dart';

import '../../../core/native/generated/vault_native_status.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/custody_fault.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/wallet/signer_network_client.dart';

part 'address_labels.dart';

class AddressScanSession {
  const AddressScanSession._(this.id, this.handle);
  final String id;
  final String handle;
  factory AddressScanSession.fromReply(Map<String, dynamic>? value, String id) {
    // Native compares the handle exactly when Dart sends it back.
    if (value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'handle'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        value['handle'] is! String) {
      throw const NativeFailure('invalid_address_session');
    }
    return AddressScanSession._(id, value['handle'] as String);
  }
}

class AddressVerification {
  static const _pqReceive = addressReceiverPqTransparent;
  static const _hybrid = addressReceiverPqHybridIronwood;
  bool get isHybrid => receiverMask == _hybrid;
  bool get isPqTransparent => receiverMask == _pqReceive;

  AddressVerification._({
    required this.handle,
    required this.verdict,
    required this.kind,
    required this.activeNetwork,
    required this.detectedNetwork,
    required this.receiverMask,
    required this.orchardState,
    required this.orchardKeys,
    required this.saplingState,
    required this.transparentState,
    required this.unsupportedMask,
    required this.searchLimit,
    required this._address,
  });
  final String handle;
  final AddressVerdict verdict;
  final AddressKind kind;
  final AddressNetwork activeNetwork;
  final AddressNetwork detectedNetwork;
  final int receiverMask;
  final AddressComponentState orchardState;

  /// Which of the account's keys owns the shielded receiver. Rust names one
  /// exactly when [orchardState] is owned.
  final AddressOrchardKeys orchardKeys;
  final AddressComponentState saplingState;
  final AddressComponentState transparentState;
  final int unsupportedMask;
  final int searchLimit;
  final Uint8List _address;
  var _closed = false;
  bool get isClosed => _closed;
  String get address => _closed ? '' : ascii.decode(_address);
  void close() {
    _closed = true;
    _address.fillRange(0, _address.length, 0);
  }

  factory AddressVerification.fromReply(
    Map<String, dynamic>? value, {
    required String id,
    required String handle,
  }) {
    if (value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'verification'}.contains) ||
        value['version'] is! int ||
        value['version'] != 3 ||
        value['id'] != id) {
      throw const NativeFailure('invalid_address_result');
    }
    final result = value['verification'];
    if (result is! Map ||
        result.length != 14 ||
        !result.keys.every(
          const {
            'handle',
            'accountIndex',
            'verdict',
            'addressKind',
            'activeNetwork',
            'detectedNetwork',
            'receiverMask',
            'orchardState',
            'orchardKeys',
            'saplingState',
            'transparentState',
            'unsupportedMask',
            'searchLimit',
            'address',
          }.contains,
        ) ||
        result['handle'] != handle ||
        result['accountIndex'] is! int ||
        result['accountIndex'] != 0) {
      throw const NativeFailure('invalid_address_result');
    }
    final verdict = _enumValue(AddressVerdict.values, result['verdict']);
    final kind = _addressKinds[result['addressKind']];
    final active = _enumValue(AddressNetwork.values, result['activeNetwork']);
    final detected = _enumValue(
      AddressNetwork.values,
      result['detectedNetwork'],
    );
    final orchard = _enumValue(
      AddressComponentState.values,
      result['orchardState'],
    );
    final keys = _enumValue(AddressOrchardKeys.values, result['orchardKeys']);
    final sapling = _enumValue(
      AddressComponentState.values,
      result['saplingState'],
    );
    final transparent = _enumValue(
      AddressComponentState.values,
      result['transparentState'],
    );
    final receivers = result['receiverMask'];
    final unsupported = result['unsupportedMask'];
    final limit = result['searchLimit'];
    final address = result['address'];
    if (verdict == null ||
        kind == null ||
        active == null ||
        detected == null ||
        orchard == null ||
        keys == null ||
        (keys != AddressOrchardKeys.absent) !=
            (orchard == AddressComponentState.ownedReceive ||
                orchard == AddressComponentState.ownedChange) ||
        sapling == null ||
        transparent == null ||
        receivers is! int ||
        receivers < 1 ||
        (receivers > _pqReceive && receivers != _hybrid) ||
        unsupported is! int ||
        limit is! int ||
        address is! String ||
        address.isEmpty ||
        (receivers != _hybrid && address.length > 512) ||
        !address.codeUnits.every((byte) => byte >= 0x21 && byte <= 0x7e) ||
        active.name != kSignerNetwork) {
      // Rust derives the verdict and component states, and native checks the
      // kind and receiver mask, before this display-only result arrives.
      throw const NativeFailure('invalid_address_result');
    }
    if (receivers == _hybrid) {
      final validVerdict = active != detected
          ? verdict == AddressVerdict.wrongNetwork &&
                orchard == AddressComponentState.notChecked
          : switch (verdict) {
              AddressVerdict.ownedReceive =>
                orchard == AddressComponentState.ownedReceive,
              AddressVerdict.ownedChange =>
                orchard == AddressComponentState.ownedChange,
              AddressVerdict.inconclusive =>
                orchard == AddressComponentState.notFoundInWindow,
              AddressVerdict.foreign =>
                orchard == AddressComponentState.foreign,
              _ => false,
            };
      if (!validVerdict ||
          // Only the switched key can own a hybrid receiver.
          keys == AddressOrchardKeys.legacy ||
          kind != AddressKind.ua ||
          !isHybridAddress(address, detected.name) ||
          unsupported != 0 ||
          limit != 0 ||
          sapling != AddressComponentState.absent ||
          transparent != AddressComponentState.absent) {
        throw const NativeFailure('invalid_address_result');
      }
    }
    return AddressVerification._(
      handle: handle,
      verdict: verdict,
      kind: kind,
      activeNetwork: active,
      detectedNetwork: detected,
      receiverMask: receivers,
      orchardState: orchard,
      orchardKeys: keys,
      saplingState: sapling,
      transparentState: transparent,
      unsupportedMask: unsupported,
      searchLimit: limit,
      address: Uint8List.fromList(ascii.encode(address)),
    );
  }
}

T? _enumValue<T extends Enum>(List<T> values, Object? raw) {
  if (raw is! String) return null;
  for (final value in values) {
    if (value.name == raw) return value;
  }
  return null;
}

abstract interface class AddressCheckClient {
  Stream<String> get privacyRevocations;
  Future<AddressScanSession> start(String id);
  Future<AddressVerification> verify(String id, String handle);
  Future<void> cancel(String id);
  Future<void> acknowledgeHidden(String id);
}

class PlatformAddressCheckClient implements AddressCheckClient {
  PlatformAddressCheckClient({required this.selectedContext})
    : _privacy = PlatformPrivacyEventClient.instance;
  final WalletContextIdentity? Function() selectedContext;
  static const _channel = PlatformCapabilityClient.channel;
  final PlatformPrivacyEventClient _privacy;
  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.addressScan);
  @override
  Future<AddressScanSession> start(String id) async =>
      AddressScanSession.fromReply(
        await _call('startVaultAddressScan', id),
        id,
      );
  @override
  Future<AddressVerification> verify(String id, String handle) async {
    return AddressVerification.fromReply(
      await _call('verifyVaultAddress', id),
      id: id,
      handle: handle,
    );
  }

  @override
  Future<void> cancel(String id) =>
      _close('cancelVaultAddressScan', id, const {'revoked', 'absent'});
  @override
  Future<void> acknowledgeHidden(String id) => _close(
    'acknowledgeVaultAddressScanHidden',
    id,
    const {'closed', 'absent'},
  );
  Future<Map<String, dynamic>?> _call(String method, String id) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_address_session');
    }
    try {
      final context =
          const {'startVaultAddressScan', 'verifyVaultAddress'}.contains(method)
          ? WalletContextCall(selectedContext)
          : null;
      final arguments = {'version': 1, 'id': id};
      final value = await _channel.invokeMapMethod<String, dynamic>(
        method,
        context?.arguments(arguments) ?? arguments,
      );
      return context?.unwrap(value) ?? value;
    } on PlatformException catch (failure) {
      final diagnostic = NativeSupportDiagnostic.tryParse(failure.details);
      throw CustodyFault.fromCode(failure.code, diagnostic: diagnostic) ??
          NativeFailure(
            const {
                  'vault_inactive',
                  'vault_busy',
                  'vault_expired',
                  'vault_denied',
                  'vault_cancelled',
                  'vault_unavailable',
                  'vault_camera_permission',
                  'vault_storage',
                  'vault_native',
                }.contains(failure.code)
                ? failure.code
                : 'address_unavailable',
            diagnostic: diagnostic,
          );
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NativeFailure('address_unavailable');
    }
  }

  Future<void> _close(String method, String id, Set<String> statuses) async {
    final value = await _call(method, id);
    if (value == null ||
        value.length != 2 ||
        !value.keys.every(const {'version', 'status'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !statuses.contains(value['status'])) {
      throw const NativeFailure('address_cleanup');
    }
  }
}
