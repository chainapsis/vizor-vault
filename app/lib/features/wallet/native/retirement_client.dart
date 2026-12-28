import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';
import '../../../core/native/custody_fault.dart';

import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/native/retirement_diagnostic.dart';

enum RetirementStatus { removed, cancelled, absent }

abstract interface class RetirementClient {
  Future<RetirementStatus> launch(String id);
  Future<RetirementStatus> cancel(String id);
}

/// The native final intent owns confirmation. Flutter receives only an exact
/// terminal receipt; absence of an attempt is never evidence of vault removal.
class PlatformRetirementClient implements RetirementClient {
  PlatformRetirementClient({this.credentialOperations});
  final CredentialOperationRunner? credentialOperations;
  static const _channel = PlatformCapabilityClient.channel;

  Future<RetirementStatus> _invoke(String method, String id) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('invalid_retirement_id');
    }
    try {
      Map<String, dynamic>? value;
      if (method == 'launchVaultRetirement') {
        final receipt = await runCredentialOperation(
          credentialOperations,
          CredentialFlow.removal,
          method,
          {'version': 1, 'id': id},
        );
        if (receipt.value == null &&
            receipt.outcome != CredentialOutcome.completed) {
          return receipt.outcome == CredentialOutcome.absent
              ? RetirementStatus.absent
              : RetirementStatus.cancelled;
        }
        value = credentialPurposeValue(receipt);
      } else {
        value = await _channel.invokeMapMethod<String, dynamic>(method, {
          'version': 1,
          'id': id,
        });
      }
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
        'refused' when method == 'launchVaultRetirement' =>
          throw const NativeFailure('retirement_refused'),
        'absent' when method == 'cancelVaultRetirement' =>
          RetirementStatus.absent,
        _ => throw const NativeFailure('invalid_retirement_response'),
      };
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      if (CustodyFault.fromCode(
            error.code,
            diagnostic: NativeSupportDiagnostic.tryParse(error.details),
          )
          case final fault?) {
        throw fault;
      }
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
