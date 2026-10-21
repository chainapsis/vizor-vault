import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_service.dart';
import 'qr_lifetime.dart';
import 'custody_fault.dart';
import 'privacy_events.dart';
import 'signer_network.dart';

class AddressScanSession {
  const AddressScanSession._(this.id, this.handle, this.lifetime);
  final String id;
  final String handle;
  final QrLifetime lifetime;
  factory AddressScanSession.fromReply(Map<String, dynamic>? value, String id) {
    if (!isPrivateOperationId(id) ||
        value == null ||
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'id', 'handle', 'lifetime'}.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        !isPrivateOperationId(value['handle']) ||
        value['handle'] == '0' * 64) {
      throw const NativeFailure('invalid_address_session');
    }
    return AddressScanSession._(
      id,
      value['handle'] as String,
      QrLifetime.fromNative(value['lifetime']),
    );
  }
}

enum AddressOwnership { external, internal, notOwned }

class AddressVerification {
  AddressVerification._(this.handle, this.ownership, this._address);
  final String handle;
  final AddressOwnership ownership;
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
        value['version'] != 1 ||
        value['id'] != id) {
      throw const NativeFailure('invalid_address_result');
    }
    final result = value['verification'];
    if (result is! Map ||
        result.length != 5 ||
        !result.keys.every(
          const {
            'handle',
            'network',
            'accountIndex',
            'ownership',
            'address',
          }.contains,
        ) ||
        result['handle'] != handle ||
        result['network'] != kSignerNetwork ||
        result['accountIndex'] is! int ||
        result['accountIndex'] != 0) {
      throw const NativeFailure('invalid_address_result');
    }
    final ownership = switch (result['ownership']) {
      'external' => AddressOwnership.external,
      'internal' => AddressOwnership.internal,
      'notOwned' => AddressOwnership.notOwned,
      _ => null,
    };
    final address = result['address'];
    // Presentation sanity for the selected single-Orchard profile. Native
    // canonical decoding and key derivation remain the ownership authority.
    if (ownership == null ||
        address is! String ||
        address.length != (kSignerNetwork == 'mainnet' ? 106 : 110) ||
        !RegExp(
          '^${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}'
          r'[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{104}$',
        ).hasMatch(address)) {
      throw const NativeFailure('invalid_address_result');
    }
    return AddressVerification._(
      handle,
      ownership,
      Uint8List.fromList(ascii.encode(address)),
    );
  }
}

abstract interface class AddressService {
  Stream<String> get privacyRevocations;
  Future<AddressScanSession> start(String id);
  Future<AddressVerification> verify(String id, String handle);
  Future<void> cancel(String id);
  Future<void> acknowledgeHidden(String id);
}

class PlatformAddressService implements AddressService {
  PlatformAddressService() : _privacy = PlatformPrivacyEvents.instance;
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final PlatformPrivacyEvents _privacy;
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
      return await _channel.invokeMapMethod<String, dynamic>(method, {
        'version': 1,
        'id': id,
      });
    } on PlatformException catch (failure) {
      throw CustodyFault.fromCode(failure.code) ??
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
          );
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
