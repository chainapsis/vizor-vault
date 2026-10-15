import 'package:flutter/services.dart';

import 'native_service.dart';

enum VaultState { empty, locked, missing, inconsistent, corrupt, unavailable }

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
  iosAccessControlMismatch('IOS-A07', VaultState.inconsistent);

  const VaultInspectionCode(this.wireId, this.state);

  final String wireId;
  final VaultState state;

  static VaultInspectionCode parse(Object? value) {
    for (final code in values) {
      if (value == code.wireId) return code;
    }
    throw const NativeFailure('invalid_vault_inventory');
  }
}

/// Public storage observations only. A locked inventory does not establish
/// payload integrity, authentication, device support or permission to sign.
class VaultInventory {
  const VaultInventory._(this.state, this.profile, this.inspectionCode);

  factory VaultInventory.fromNative(Map<String, dynamic> source) {
    const allowed = {'version', 'state', 'profile', 'inspectionCode'};
    if (source['version'] is! int ||
        source['version'] != 1 ||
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
      _ => throw const NativeFailure('invalid_vault_inventory'),
    };
    final profile = source['profile'];
    if (state == VaultState.locked) {
      if (!const {
        'android-strongbox',
        'android-tee',
        'ios-keychain-user-presence',
      }.contains(profile)) {
        throw const NativeFailure('invalid_vault_inventory');
      }
    } else if (source.containsKey('profile')) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    final inspectionCode = source.containsKey('inspectionCode')
        ? VaultInspectionCode.parse(source['inspectionCode'])
        : null;
    if (inspectionCode != null && inspectionCode.state != state) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    return VaultInventory._(state, profile as String?, inspectionCode);
  }

  final VaultState state;
  final String? profile;
  final VaultInspectionCode? inspectionCode;
}

abstract interface class VaultService {
  Future<VaultInventory> inventory();
}

class PlatformVaultService implements VaultService {
  static const _channel = MethodChannel('com.chainapsis.seal/native');

  @override
  Future<VaultInventory> inventory() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'vaultInventory',
      );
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
