import 'package:flutter/services.dart';

import 'native_service.dart';
import 'privacy_events.dart';
import 'retirement_diagnostic.dart';

enum RetirementStatus { removed, cancelled, absent }

abstract interface class RetirementService {
  Future<RetirementStatus> launch(String id);
  Future<RetirementStatus> cancel(String id);
}

/// The native final intent owns confirmation. Flutter receives only an exact
/// terminal receipt; absence of an attempt is never evidence of vault removal.
class PlatformRetirementService implements RetirementService {
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');

  Future<RetirementStatus> _invoke(String method, String id) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_retirement_id');
    }
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(method, {
        'version': 1,
        'id': id,
      });
      if (value == null ||
          value.length != 3 ||
          !value.keys.every(const {'version', 'id', 'status'}.contains) ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['id'] != id) {
        throw const NativeFailure('invalid_retirement_response');
      }
      return switch (value['status']) {
        'removed' => RetirementStatus.removed,
        'cancelled' => RetirementStatus.cancelled,
        'absent' when method == 'cancelVaultRetirement' =>
          RetirementStatus.absent,
        _ => throw const NativeFailure('invalid_retirement_response'),
      };
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw NativeFailure(
        const {
              'vault_storage',
              'vault_busy',
              'vault_inactive',
              'vault_cancelled',
            }.contains(error.code)
            ? error.code
            : 'retirement_unconfirmed',
        retirementDiagnostic:
            const {'vault_storage', 'vault_cancelled'}.contains(error.code)
            ? RetirementDiagnostic.tryParse(error.details)
            : null,
      );
    } catch (_) {
      throw const NativeFailure('retirement_unconfirmed');
    }
  }

  @override
  Future<RetirementStatus> launch(String id) =>
      _invoke('launchVaultRetirement', id);

  @override
  Future<RetirementStatus> cancel(String id) =>
      _invoke('cancelVaultRetirement', id);
}
