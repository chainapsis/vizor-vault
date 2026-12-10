import '../../../core/native/session_state.dart';
import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';

import 'package:flutter/services.dart';

import '../../../core/native/native_outcome.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/wallet/signer_network_client.dart';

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
  iosAccessControlMismatch('IOS-A07', VaultState.inconsistent),
  channelBusy('APP-I01', VaultState.unavailable),
  channelInactive('APP-I02', VaultState.unavailable),
  channelStorage('APP-I03', VaultState.unavailable),
  invalidInventory('APP-I04', VaultState.unavailable),
  channelUnavailable('APP-I05', VaultState.unavailable),
  inspectionCancelled('APP-I06', VaultState.unavailable),
  inspectionDenied('APP-I07', VaultState.unavailable),
  inspectionExpired('APP-I08', VaultState.unavailable),
  networkMismatch('APP-I09', VaultState.unavailable);

  const VaultInspectionCode(this.wireId, this.state);

  final String wireId;
  final VaultState state;

  static VaultInspectionCode parse(Object? value) {
    for (final code in values) {
      if (value == code.wireId) return code;
    }
    throw const NativeFailure('invalid_vault_inventory');
  }

  static VaultInspectionCode fromFailure(String code) =>
      switch (NativeFailureInfo(NativeFailure(code)).kind) {
        NativeFailureKind.busy => channelBusy,
        NativeFailureKind.inactive => channelInactive,
        NativeFailureKind.storage => channelStorage,
        NativeFailureKind.invalidInventory => invalidInventory,
        NativeFailureKind.cancelled => inspectionCancelled,
        NativeFailureKind.denied => inspectionDenied,
        NativeFailureKind.expired => inspectionExpired,
        NativeFailureKind.networkMismatch => networkMismatch,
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
    this.setupInterrupted,
  );

  factory VaultInventory.fromNative(Map<String, dynamic> source) {
    const allowed = {
      'version',
      'state',
      'profile',
      'inspectionCode',
      'recoveryEligible',
      'setupInterruption',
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
      _ => throw const NativeFailure('invalid_vault_inventory'),
    };
    final recoveryEligible = source['recoveryEligible'] as bool;
    final profile = source['profile'];
    if (state == VaultState.locked) {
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
    if (recoveryEligible && state != VaultState.locked ||
        state == VaultState.locked && !recoveryEligible) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    final inspectionCode = source.containsKey('inspectionCode')
        ? VaultInspectionCode.parse(source['inspectionCode'])
        : null;
    if (inspectionCode != null && inspectionCode.state != state) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    final setupInterrupted = source.containsKey('setupInterruption');
    if (setupInterrupted &&
        (source['setupInterruption'] != 'vault_recovery_interrupted' ||
            state != VaultState.empty)) {
      throw const NativeFailure('invalid_vault_inventory');
    }
    return VaultInventory._(
      state,
      profile as String?,
      inspectionCode,
      recoveryEligible,
      setupInterrupted,
    );
  }

  final VaultState state;
  final bool setupInterrupted;
  final String? profile;
  final VaultInspectionCode? inspectionCode;

  /// Public metadata only. The native phrase path still authenticates and
  /// rechecks the exact storage form before revealing recovery words.
  final bool recoveryEligible;
}

sealed class VaultEntryResult {
  const VaultEntryResult();

  static VaultEntryResult fromNative(Map<String, dynamic> source) {
    if (source['version'] is! int || source['version'] != 2) {
      throw const NativeFailure('invalid_vault_entry_result');
    }
    switch (source['status']) {
      case 'opened':
      case 'observed':
        if (source.length != 3 ||
            !source.keys.every(
              const {'version', 'status', 'inventory'}.contains,
            ) ||
            source['inventory'] is! Map) {
          throw const NativeFailure('invalid_vault_entry_result');
        }
        final inventory = VaultInventory.fromNative(
          Map<String, dynamic>.from(source['inventory'] as Map),
        );
        final opened = source['status'] == 'opened';
        if (opened != (inventory.state == VaultState.locked)) {
          throw const NativeFailure('invalid_vault_entry_result');
        }
        return opened
            ? VaultEntryOpened(inventory)
            : VaultEntryObserved(inventory);
      case 'cancelled':
        if (source.length != 2 ||
            !source.keys.every(const {'version', 'status'}.contains)) {
          throw const NativeFailure('invalid_vault_entry_result');
        }
        return const VaultEntryCancelled();
      default:
        throw const NativeFailure('invalid_vault_entry_result');
    }
  }
}

final class VaultEntryOpened extends VaultEntryResult {
  const VaultEntryOpened(this.inventory);
  final VaultInventory inventory;
}

final class VaultEntryObserved extends VaultEntryResult {
  const VaultEntryObserved(this.inventory);
  final VaultInventory inventory;
}

final class VaultEntryCancelled extends VaultEntryResult {
  const VaultEntryCancelled();
}

enum PasscodeChangeOutcome { changed, cancelled }

enum WalletAdditionResult { locked, full }

final class VaultUnlockSettings {
  const VaultUnlockSettings({
    required this.usesPassword,
    required this.biometricName,
    required this.biometricEnabled,
    required this.biometricAvailable,
  });

  final bool usesPassword;
  final String biometricName;
  final bool biometricEnabled;
  final bool biometricAvailable;

  String get credentialLabel => usesPassword ? 'Password' : 'PIN';

  String get methodLabel => _credentialSteps(
    credentialLabel,
    biometricName,
    thenBiometrics: biometricEnabled,
  );
}

enum VaultSigningPolicy { credential, credentialThenBiometrics }

enum VaultSigningConfigurationOutcome { configured, cancelled }

final class VaultSigningSettings {
  const VaultSigningSettings({
    required this.usesPassword,
    required this.biometricName,
    required this.biometricEnabled,
    required this.biometricAvailable,
    required this.policy,
  });

  final bool usesPassword;
  final String biometricName;
  final bool biometricEnabled;
  final bool biometricAvailable;
  final VaultSigningPolicy policy;

  String get credentialLabel => usesPassword ? 'Password' : 'PIN';

  String get policyLabel => _credentialSteps(
    credentialLabel,
    biometricName,
    thenBiometrics: policy == VaultSigningPolicy.credentialThenBiometrics,
  );
}

String _credentialSteps(
  String credential,
  String biometric, {
  required bool thenBiometrics,
}) => thenBiometrics ? '$credential, then $biometric' : credential;

abstract interface class VaultClient implements SessionStateEventClient {
  Future<void> verifyNetwork();
  Future<VaultInventory> inventory();
  Future<bool> capacityReached();
  Future<VaultEntryResult> inspect();
  Future<void> lockWallet({bool publicFramePainted = false});
  Future<WalletAdditionResult> beginWalletAddition({
    bool publicFramePainted = false,
  });
  Future<PasscodeChangeOutcome> changePasscode(String id);
  Future<PasscodeChangeOutcome> cancelPasscodeChange(String id);
  Future<VaultUnlockSettings> readUnlockSettings();
  Future<void> configureBiometrics();
  Future<VaultSigningSettings> readSigningSettings();
  Future<VaultSigningConfigurationOutcome> configureSigningSettings(
    VaultSigningPolicy policy,
  );
  Future<void> acknowledgeSetupInterruption();
}

class PlatformVaultClient implements VaultClient {
  @override
  Stream<SessionState> get sessionStates =>
      PlatformSessionStateEvents.instance.sessionStates;
  PlatformVaultClient({this.credentialOperations});
  final CredentialOperationRunner? credentialOperations;
  static const _channel = PlatformCapabilityClient.channel;

  @override
  Future<void> verifyNetwork() => verifyNativeSignerNetwork();

  @override
  Future<VaultInventory> inventory() => _observe('vaultInventory');

  @override
  Future<bool> capacityReached() async {
    try {
      final result = await _channel.invokeMethod<bool>('vaultCapacityReached');
      if (result == null) {
        throw const NativeFailure('vault_inventory_unavailable');
      }
      return result;
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.inventory);
    } catch (_) {
      throw const NativeFailure('vault_inventory_unavailable');
    }
  }

  @override
  Future<VaultEntryResult> inspect() async {
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.unlock,
        'vaultInspect',
        const {'version': 2},
      );
      if (receipt.outcome == CredentialOutcome.cancelled &&
          receipt.value == null) {
        return const VaultEntryCancelled();
      }
      final result = credentialPurposeValue(receipt);
      if (result == null) {
        throw const NativeFailure('invalid_vault_entry_result');
      }
      return VaultEntryResult.fromNative(result);
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      // This is a PIN presentation refusal, not an inventory/storage outcome.
      // Keep it scoped to explicit entry; passive observation stays unchanged.
      if (error.code == 'vault_screen_capture_active' ||
          error.code == 'vault_screenshot_taken') {
        throw NativeFailure(
          error.code,
          diagnostic: NativeSupportDiagnostic.tryParse(error.details),
        );
      }
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.inventory);
    } catch (_) {
      throw const NativeFailure('invalid_vault_entry_result');
    }
  }

  @override
  Future<WalletAdditionResult> beginWalletAddition({
    bool publicFramePainted = false,
  }) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'beginWalletAddition',
        {'version': 1, if (publicFramePainted) 'publicFramePainted': true},
      );
      if (result == null ||
          result.length != 2 ||
          !result.keys.every(const {'version', 'status'}.contains) ||
          result['version'] is! int ||
          result['version'] != 1) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      return switch (result['status']) {
        'locked' => WalletAdditionResult.locked,
        'full' => WalletAdditionResult.full,
        _ => throw const NativeFailure('wallet_lock_unconfirmed'),
      };
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.inventory);
    } catch (_) {
      throw const NativeFailure('wallet_lock_unconfirmed');
    }
  }

  @override
  Future<void> lockWallet({bool publicFramePainted = false}) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'lockVaultWallet',
        {'version': 1, if (publicFramePainted) 'publicFramePainted': true},
      );
      if (result == null ||
          result.length != 2 ||
          !result.keys.every(const {'version', 'status'}.contains) ||
          result['version'] is! int ||
          result['version'] != 1 ||
          result['status'] != 'locked') {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.inventory);
    } catch (_) {
      // An uncertain acknowledgement cannot restore the former selected UI.
      throw const NativeFailure('wallet_lock_unconfirmed');
    }
  }

  @override
  Future<PasscodeChangeOutcome> changePasscode(String id) =>
      _passcodeAction('launchVaultPasscodeChange', id);

  @override
  Future<PasscodeChangeOutcome> cancelPasscodeChange(String id) =>
      _passcodeAction('cancelVaultPasscodeChange', id);

  @override
  Future<VaultUnlockSettings> readUnlockSettings() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'readVaultUnlockSettings',
      );
      if (result
          case {
            'version': final int version,
            'method': final String method,
            'biometricName': final String name,
            'biometricEnabled': final bool enabled,
            'biometricAvailable': final bool available,
          }
          when version == 1 &&
              result.length == 5 &&
              const {'pin', 'password'}.contains(method) &&
              const {
                'Face ID',
                'Touch ID',
                'Optic ID',
                'Fingerprint',
                'Biometrics',
              }.contains(name)) {
        return VaultUnlockSettings(
          usesPassword: method == 'password',
          biometricName: name,
          biometricEnabled: enabled,
          biometricAvailable: available,
        );
      }
      throw const NativeFailure('invalid_vault_unlock_settings');
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.passphrase);
    } catch (_) {
      throw const NativeFailure('invalid_vault_unlock_settings');
    }
  }

  @override
  Future<void> configureBiometrics() async {
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.biometricRemoval,
        'configureVaultBiometrics',
        const {'version': 1},
      );
      if (receipt.outcome == CredentialOutcome.cancelled &&
          receipt.value == null) {
        return;
      }
      final result = credentialPurposeValue(receipt);
      if (result == null ||
          result.length != 2 ||
          result['version'] is! int ||
          result['version'] != 1 ||
          !const {'configured', 'cancelled'}.contains(result['status'])) {
        throw const NativeFailure('invalid_biometric_configuration_result');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.passphrase);
    } catch (_) {
      throw const NativeFailure('invalid_biometric_configuration_result');
    }
  }

  @override
  Future<VaultSigningSettings> readSigningSettings() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'readVaultSigningSettings',
      );
      if (result
          case {
            'version': final int version,
            'method': final String method,
            'biometricName': final String name,
            'biometricEnabled': final bool enabled,
            'biometricAvailable': final bool available,
            'policy': final String policy,
          }
          when version == 1 &&
              result.length == 6 &&
              const {'pin', 'password'}.contains(method) &&
              const {
                'Face ID',
                'Touch ID',
                'Optic ID',
                'Fingerprint',
                'Biometrics',
              }.contains(name)) {
        return VaultSigningSettings(
          usesPassword: method == 'password',
          biometricName: name,
          biometricEnabled: enabled,
          biometricAvailable: available,
          policy: switch (policy) {
            'credential' => VaultSigningPolicy.credential,
            'credentialThenBiometrics' =>
              VaultSigningPolicy.credentialThenBiometrics,
            _ => throw const NativeFailure('invalid_vault_signing_settings'),
          },
        );
      }
      throw const NativeFailure('invalid_vault_signing_settings');
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.passphrase);
    } catch (_) {
      throw const NativeFailure('invalid_vault_signing_settings');
    }
  }

  @override
  Future<VaultSigningConfigurationOutcome> configureSigningSettings(
    VaultSigningPolicy policy,
  ) async {
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.signingPolicy,
        'configureVaultSigningSettings',
        {'version': 1, 'policy': policy.name},
      );
      if (receipt.outcome == CredentialOutcome.cancelled &&
          receipt.value == null) {
        return VaultSigningConfigurationOutcome.cancelled;
      }
      final result = credentialPurposeValue(receipt);
      if (result == null ||
          result.length != 2 ||
          result['version'] is! int ||
          result['version'] != 1) {
        throw const NativeFailure('invalid_vault_signing_configuration_result');
      }
      return switch (result['status']) {
        'configured' => VaultSigningConfigurationOutcome.configured,
        'cancelled' => VaultSigningConfigurationOutcome.cancelled,
        _ => throw const NativeFailure(
          'invalid_vault_signing_configuration_result',
        ),
      };
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.passphrase);
    } catch (_) {
      throw const NativeFailure('invalid_vault_signing_configuration_result');
    }
  }

  Future<PasscodeChangeOutcome> _passcodeAction(
    String method,
    String id,
  ) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_passcode_change_id');
    }
    try {
      Map<String, dynamic>? result;
      if (method == 'launchVaultPasscodeChange') {
        while (true) {
          final receipt = await runCredentialOperation(
            credentialOperations,
            CredentialFlow.change,
            method,
            {'version': 1, 'id': id},
          );
          if (receipt.outcome == CredentialOutcome.cancelled &&
              receipt.value == null) {
            return PasscodeChangeOutcome.cancelled;
          }
          result = credentialPurposeValue(receipt);
          if (result != null && result['status'] == 'rewound') {
            if (receipt.outcome != CredentialOutcome.cancelled ||
                result.length != 3 ||
                result['version'] is! int ||
                result['version'] != 1 ||
                result['id'] != id) {
              throw const NativeFailure('invalid_passcode_change_result');
            }
            continue;
          }
          break;
        }
      } else {
        result = await _channel.invokeMapMethod<String, dynamic>(method, {
          'version': 1,
          'id': id,
        });
      }
      if (result == null ||
          result.length != 3 ||
          !result.keys.every(const {'version', 'id', 'status'}.contains) ||
          result['version'] is! int ||
          result['version'] != 1 ||
          result['id'] != id) {
        throw const NativeFailure('invalid_passcode_change_result');
      }
      return switch (result['status']) {
        'changed' => PasscodeChangeOutcome.changed,
        'cancelled' => PasscodeChangeOutcome.cancelled,
        _ => throw const NativeFailure('invalid_passcode_change_result'),
      };
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.passphrase);
    } catch (_) {
      throw const NativeFailure('invalid_passcode_change_result');
    }
  }

  @override
  Future<void> acknowledgeSetupInterruption() async {
    try {
      final response = await _channel.invokeMapMethod<String, dynamic>(
        'acknowledgeSetupInterruption',
        {'version': 1, 'code': 'vault_recovery_interrupted'},
      );
      if (response == null ||
          response.length != 2 ||
          response['version'] is! int ||
          response['version'] != 1 ||
          !const {'acknowledged', 'absent'}.contains(response['status'])) {
        throw const NativeFailure('invalid_setup_interruption_ack');
      }
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NativeFailure('setup_interruption_ack_unavailable');
    }
  }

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
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.inventory);
    } catch (_) {
      throw const NativeFailure('vault_inventory_unavailable');
    }
  }
}
