import 'package:flutter/services.dart';

import 'native_service.dart';

enum VaultState { empty, locked, missing, inconsistent, corrupt, unavailable }

/// Public storage observations only. A locked inventory does not establish
/// payload integrity, authentication, device support or permission to sign.
class VaultInventory {
  const VaultInventory._(this.state, this.profile);

  factory VaultInventory.fromNative(Map<String, dynamic> source) {
    const allowed = {'version', 'state', 'profile'};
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
    return VaultInventory._(state, profile as String?);
  }

  final VaultState state;
  final String? profile;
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
