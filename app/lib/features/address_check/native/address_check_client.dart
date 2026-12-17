import '../../../core/wallet/wallet_context.dart';

import 'dart:convert';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/custody_fault.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/wallet/signer_network_client.dart';

class AddressScanSession {
  const AddressScanSession._(this.id, this.handle);
  final String id;
  final String handle;
  factory AddressScanSession.fromReply(Map<String, dynamic>? value, String id) {
    if (!isPrivateOperationId(id) ||
        value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'handle'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        !isPrivateOperationId(value['handle']) ||
        value['handle'] == '0' * 64) {
      throw const NativeFailure('invalid_address_session');
    }
    return AddressScanSession._(id, value['handle'] as String);
  }
}

enum AddressVerdict {
  ownedReceive,
  ownedChange,
  ownedMixed,
  foreign,
  inconclusive,
  partial,
  mixedMismatch,
  unsupported,
  wrongNetwork,
  unavailableNetwork,
}

enum AddressKind { ua, p2pkh, p2sh, tex, sapling, sprout }

enum AddressNetwork { mainnet, testnet, regtest }

enum AddressComponentState {
  absent,
  ownedReceive,
  ownedChange,
  foreign,
  notFoundInWindow,
  notChecked,
}

class AddressVerification {
  static const _pqReceive = 0x20;
  bool get isQuantumSafe => receiverMask == _pqReceive;

  AddressVerification._({
    required this.handle,
    required this.verdict,
    required this.kind,
    required this.activeNetwork,
    required this.detectedNetwork,
    required this.receiverMask,
    required this.orchardState,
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
    if (!isPrivateOperationId(id) ||
        !isPrivateOperationId(handle) ||
        handle == '0' * 64 ||
        value == null ||
        value.length != 3 ||
        !value.keys.every(const {'version', 'id', 'verification'}.contains) ||
        value['version'] is! int ||
        value['version'] != 2 ||
        value['id'] != id) {
      throw const NativeFailure('invalid_address_result');
    }
    final result = value['verification'];
    if (result is! Map ||
        result.length != 13 ||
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
    final kind = switch (result['addressKind']) {
      'UA' => AddressKind.ua,
      'P2PKH' => AddressKind.p2pkh,
      'P2SH' => AddressKind.p2sh,
      'TEX' => AddressKind.tex,
      'Sapling' => AddressKind.sapling,
      'Sprout' => AddressKind.sprout,
      _ => null,
    };
    final active = _enumValue(AddressNetwork.values, result['activeNetwork']);
    final detected = _enumValue(
      AddressNetwork.values,
      result['detectedNetwork'],
    );
    final orchard = _enumValue(
      AddressComponentState.values,
      result['orchardState'],
    );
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
        sapling == null ||
        transparent == null ||
        receivers is! int ||
        receivers < 1 ||
        receivers > _pqReceive ||
        unsupported is! int ||
        unsupported != (receivers & 0x18) ||
        limit is! int ||
        address is! String ||
        address.isEmpty ||
        address.length > 512 ||
        !address.codeUnits.every((byte) => byte >= 0x21 && byte <= 0x7e) ||
        active.name != kSignerNetwork ||
        !_legalKindMask(kind, receivers) ||
        !_validStates(
          verdict,
          active,
          detected,
          receivers,
          orchard,
          sapling,
          transparent,
          unsupported,
          limit,
        )) {
      throw const NativeFailure('invalid_address_result');
    }
    return AddressVerification._(
      handle: handle,
      verdict: verdict,
      kind: kind,
      activeNetwork: active,
      detectedNetwork: detected,
      receiverMask: receivers,
      orchardState: orchard,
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

bool _legalKindMask(AddressKind kind, int mask) => switch (kind) {
  AddressKind.ua =>
    mask == AddressVerification._pqReceive ||
        (mask >= 1 && mask <= 0x1f && mask & 0x0a != 0x0a),
  AddressKind.p2pkh || AddressKind.tex => mask == 2,
  AddressKind.p2sh => mask == 8,
  AddressKind.sapling => mask == 4,
  AddressKind.sprout => mask == 16,
};

bool _validStates(
  AddressVerdict verdict,
  AddressNetwork active,
  AddressNetwork detected,
  int receivers,
  AddressComponentState orchard,
  AddressComponentState sapling,
  AddressComponentState transparent,
  int unsupported,
  int limit,
) {
  if (receivers == AddressVerification._pqReceive) {
    return active != AddressNetwork.regtest &&
        active == detected &&
        verdict == AddressVerdict.ownedReceive &&
        orchard == AddressComponentState.absent &&
        sapling == AddressComponentState.absent &&
        transparent == AddressComponentState.ownedReceive &&
        unsupported == 0 &&
        limit == 0;
  }
  final hasO = receivers & 1 != 0,
      hasT = receivers & 2 != 0,
      hasS = receivers & 4 != 0;
  if (hasO == (orchard == AddressComponentState.absent) ||
      orchard == AddressComponentState.notFoundInWindow ||
      hasS == (sapling == AddressComponentState.absent) ||
      sapling == AddressComponentState.notFoundInWindow ||
      hasT == (transparent == AddressComponentState.absent) ||
      transparent == AddressComponentState.foreign) {
    return false;
  }
  if (detected == AddressNetwork.regtest || detected != active) {
    return verdict ==
            (detected == AddressNetwork.regtest
                ? AddressVerdict.unavailableNetwork
                : AddressVerdict.wrongNetwork) &&
        orchard ==
            (hasO
                ? AddressComponentState.notChecked
                : AddressComponentState.absent) &&
        sapling ==
            (hasS
                ? AddressComponentState.notChecked
                : AddressComponentState.absent) &&
        transparent ==
            (hasT
                ? AddressComponentState.notChecked
                : AddressComponentState.absent) &&
        limit == 0;
  }
  if (hasO &&
          !const {
            AddressComponentState.ownedReceive,
            AddressComponentState.ownedChange,
            AddressComponentState.foreign,
          }.contains(orchard) ||
      hasT &&
          !const {
            AddressComponentState.ownedReceive,
            AddressComponentState.ownedChange,
            AddressComponentState.notFoundInWindow,
          }.contains(transparent) ||
      hasS &&
          !const {
            AddressComponentState.ownedReceive,
            AddressComponentState.ownedChange,
            AddressComponentState.foreign,
          }.contains(sapling) ||
      (hasT ? limit != 256 : limit != 0)) {
    return false;
  }
  final states = [if (hasO) orchard, if (hasS) sapling, if (hasT) transparent];
  final AddressVerdict reduced;
  if (unsupported == 0 &&
      states.every(
        (state) =>
            state == AddressComponentState.ownedReceive ||
            state == AddressComponentState.ownedChange,
      )) {
    reduced =
        states.every((state) => state == AddressComponentState.ownedReceive)
        ? AddressVerdict.ownedReceive
        : states.every((state) => state == AddressComponentState.ownedChange)
        ? AddressVerdict.ownedChange
        : AddressVerdict.ownedMixed;
  } else if (hasO && orchard == AddressComponentState.foreign ||
      hasS && sapling == AddressComponentState.foreign) {
    reduced = receivers == 1 || receivers == 4
        ? AddressVerdict.foreign
        : AddressVerdict.mixedMismatch;
  } else if (unsupported != 0 &&
      states.any(
        (state) =>
            state == AddressComponentState.ownedReceive ||
            state == AddressComponentState.ownedChange,
      )) {
    reduced = AddressVerdict.partial;
  } else if (!hasO && !hasS && !hasT) {
    reduced = AddressVerdict.unsupported;
  } else {
    reduced = AddressVerdict.inconclusive;
  }
  return verdict == reduced;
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
    if (!isPrivateOperationId(handle) || handle == '0' * 64) {
      throw const NativeFailure('invalid_address_session');
    }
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
