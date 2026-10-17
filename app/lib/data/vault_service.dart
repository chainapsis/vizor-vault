import 'package:flutter/services.dart';

import 'native_service.dart';
import 'signer_network.dart';

enum VaultState {
  empty,
  locked,
  missing,
  inconsistent,
  corrupt,
  unavailable,
  adoptionRequired,
  adoptionIncomplete,
  networkMismatch,
}

enum VaultInspectionCode {
  iosMarkerCorrupt('IOS-M01', VaultState.corrupt),
  iosMarkerUnavailable('IOS-M02', VaultState.unavailable),
  iosMarkerMissing('IOS-M03', VaultState.inconsistent),
  iosKeychainMissing('IOS-K01', VaultState.missing),
  iosKeychainCorrupt('IOS-K02', VaultState.corrupt),
  iosInteractionRequired('IOS-K03', VaultState.unavailable),
  iosKeychainUnavailable('IOS-K04', VaultState.unavailable),
  iosKeychainFailure('IOS-K05', VaultState.unavailable),
  iosAttributesInvalid('IOS-A00', VaultState.inconsistent),
  iosServiceMismatch('IOS-A01', VaultState.inconsistent),
  iosAccountMismatch('IOS-A02', VaultState.inconsistent),
  iosSynchronizationMismatch('IOS-A03', VaultState.inconsistent),
  iosAccessibilityMismatch('IOS-A04', VaultState.inconsistent),
  iosPolicyMismatch('IOS-A05', VaultState.inconsistent),
  iosUnexpectedData('IOS-A06', VaultState.inconsistent),
  iosAccessControlMismatch('IOS-A07', VaultState.inconsistent),
  iosLegacyNotAdoptable('IOS-N02', VaultState.networkMismatch),
  iosLegacyResidue('IOS-N03', VaultState.adoptionIncomplete),
  iosForeignNetwork('IOS-N04', VaultState.networkMismatch),
  iosUnexpectedIdentity('IOS-N05', VaultState.inconsistent),
  iosLegacyProtection('IOS-N06', VaultState.unavailable),
  channelBusy('APP-I01', VaultState.unavailable),
  channelInactive('APP-I02', VaultState.unavailable),
  channelStorage('APP-I03', VaultState.unavailable),
  invalidInventory('APP-I04', VaultState.unavailable),
  channelUnavailable('APP-I05', VaultState.unavailable),
  inspectionCancelled('APP-I06', VaultState.unavailable),
  inspectionDenied('APP-I07', VaultState.unavailable),
  inspectionExpired('APP-I08', VaultState.unavailable),
  networkMismatch('APP-I09', VaultState.unavailable),
  entryAuthenticationRequired('APP-I10', VaultState.unavailable);

  const VaultInspectionCode(this.wireId, this.state);

  final String wireId;
  final VaultState state;

  static VaultInspectionCode parse(Object? value) {
    for (final code in values) {
      if (value == code.wireId) return code;
    }
    throw const NativeFailure('invalid_vault_inventory');
  }

  static VaultInspectionCode fromFailure(String code) => switch (code) {
    'vault_busy' => channelBusy,
    'vault_inactive' => channelInactive,
    'vault_storage' => channelStorage,
    'invalid_vault_inventory' => invalidInventory,
    'vault_cancelled' => inspectionCancelled,
    'vault_denied' => inspectionDenied,
    'vault_expired' => inspectionExpired,
    'vault_network_mismatch' => networkMismatch,
    'vault_authentication_required' => entryAuthenticationRequired,
    _ => channelUnavailable,
  };
}

/// Public storage observations only. A locked inventory does not establish
/// payload integrity, authentication, device support or permission to sign.
class VaultInventory {
  const VaultInventory._(
    this.state,
    this.profile,
    this.inspectionCode,
    this.recoveryEligible,
  );

  factory VaultInventory.fromNative(Map<String, dynamic> source) {
    const allowed = {
      'version',
      'state',
      'profile',
      'inspectionCode',
      'recoveryEligible',
    };
    if (source['version'] is! int ||
        source['version'] != 1 ||
        source['recoveryEligible'] is! bool ||
        source.keys.any((key) => !allowed.contains(key))) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    final state = switch (source['state']) {
      'empty' => VaultState.empty,
      'locked' => VaultState.locked,
      'missing' => VaultState.missing,
      'inconsistent' => VaultState.inconsistent,
      'corrupt' => VaultState.corrupt,
      'unavailable' => VaultState.unavailable,
      'adoptionRequired' => VaultState.adoptionRequired,
      'adoptionIncomplete' => VaultState.adoptionIncomplete,
      'networkMismatch' => VaultState.networkMismatch,
      _ => throw const NativeFailure('invalid_vault_inventory'),
    };
    final recoveryEligible = source['recoveryEligible'] as bool;
    final profile = source['profile'];
    if (const {
          VaultState.locked,
          VaultState.adoptionRequired,
          VaultState.adoptionIncomplete,
        }.contains(state) ||
        state == VaultState.networkMismatch && recoveryEligible) {
      if (!const {
        'android-strongbox',
        'android-tee',
        'ios-keychain-device-passcode',
      }.contains(profile)) {
        throw const NativeFailure('invalid_vault_inventory');
      }
    } else if (source.containsKey('profile')) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    if (recoveryEligible &&
            !const {
              VaultState.locked,
              VaultState.adoptionRequired,
              VaultState.networkMismatch,
            }.contains(state) ||
        state == VaultState.locked && !recoveryEligible ||
        state == VaultState.adoptionIncomplete && recoveryEligible) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    final inspectionCode = source.containsKey('inspectionCode')
        ? VaultInspectionCode.parse(source['inspectionCode'])
        : null;
    if (inspectionCode != null && inspectionCode.state != state) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    if (const {
          VaultInspectionCode.iosLegacyNotAdoptable,
          VaultInspectionCode.iosForeignNetwork,
        }.contains(inspectionCode) &&
        !recoveryEligible) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    return VaultInventory._(
      state,
      profile as String?,
      inspectionCode,
      recoveryEligible,
    );
  }

  final VaultState state;
  final String? profile;
  final VaultInspectionCode? inspectionCode;

  /// Public metadata only. The native phrase path still authenticates and
  /// rechecks the exact storage form before revealing recovery words.
  final bool recoveryEligible;
}

abstract interface class VaultService {
  Future<void> verifyNetwork();
  Future<VaultInventory> inventory();
  Future<VaultInventory> inspect();
}

class PlatformVaultService implements VaultService {
  static const _channel = MethodChannel('com.chainapsis.seal/native');

  @override
  Future<void> verifyNetwork() => verifyNativeSignerNetwork();

  @override
  Future<VaultInventory> inventory() => _observe('vaultInventory');

  @override
  Future<VaultInventory> inspect() => _observe('vaultInspect');

  Future<VaultInventory> _observe(String method) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(method);
      if (result == null) {
        throw const NativeFailure('invalid_vault_inventory');
      }
      return VaultInventory.fromNative(result);
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailure(
        const {
              'vault_busy',
              'vault_inactive',
              'vault_storage',
              'vault_cancelled',
              'vault_denied',
              'vault_expired',
              'vault_authentication_required',
              'invalid_vault_inventory',
              'invalid_argument',
            }.contains(error.code)
            ? error.code
            : 'vault_inventory_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('vault_inventory_unavailable');
    }
  }
}
