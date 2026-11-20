import 'package:flutter/services.dart';

import 'native_service.dart';

enum RecoveryMode { create, restore, createDice }

enum RecoveryProfile {
  androidStrongBox('android-strongbox'),
  androidTee('android-tee'),
  iosKeychain('ios-keychain-device-passcode');

  const RecoveryProfile(this.wireId);
  final String wireId;
}

enum RecoveryOutcome {
  completed,
  cancelled,
  cancelledAfterBackupExhaustion,
  capacityReached,
}

abstract interface class RecoveryService {
  Future<RecoveryOutcome> launch(RecoveryMode mode, RecoveryProfile profile);
}

/// Launches native secret UI independently of the serialized review channel.
/// No words, draft tokens, confirmation answers or protected bytes are returned.
class PlatformRecoveryService implements RecoveryService {
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');

  @override
  Future<RecoveryOutcome> launch(
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'launchRecovery',
        {'version': 1, 'mode': mode.name, 'profile': profile.wireId},
      );
      if (value == null ||
          value.length != 2 ||
          value['version'] is! int ||
          value['version'] != 1) {
        throw const NativeFailure('invalid_recovery_result');
      }
      return switch (value['status']) {
        'completed' => RecoveryOutcome.completed,
        'cancelled' => RecoveryOutcome.cancelled,
        _ => throw const NativeFailure('invalid_recovery_result'),
      };
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      if (error.code == 'vault_wallet_full') {
        return RecoveryOutcome.capacityReached;
      }
      if (error.code == 'vault_backup_exhausted' &&
          mode != RecoveryMode.restore) {
        return RecoveryOutcome.cancelledAfterBackupExhaustion;
      }
      const allowed = {
        'invalid_argument',
        'vault_inactive',
        'vault_busy',
        'vault_expired',
        'vault_denied',
        'vault_unavailable',
        'vault_already_exists',
        'vault_missing',
        'vault_corrupt',
        'vault_storage',
        'vault_native',
        'vault_not_empty',
        'vault_wallet_full',
        'vault_recovery_interrupted',
        'vault_screen_capture_active',
        'vault_recovery_screenshot_exposure',
      };
      throw NativeFailure(
        allowed.contains(error.code) ? error.code : 'recovery_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('recovery_unavailable');
    }
  }
}
