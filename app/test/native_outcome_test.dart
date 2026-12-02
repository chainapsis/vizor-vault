import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_outcome.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

void main() {
  test('storage channel classification retains its fixed support reason', () {
    expect(
      VaultInspectionCode.fromFailure('vault_storage'),
      VaultInspectionCode.channelStorage,
    );
  });
  test(
    'busy and inactive are deferred; denial is an operation failure',
    () async {
      for (final code in ['vault_busy', 'vault_inactive', 'busy', 'inactive']) {
        final result = await NativeOutcome.capture<void>(
          () => Future.error(NativeFailure(code)),
          operation: NativeOperation.inventory,
        );
        expect(result, isA<NativeDeferred<void>>());
        expect(result.protectedReadReturn, ProtectedReadReturn.notAdmitted);
      }
      final result = await NativeOutcome.capture<void>(
        () => Future.error(const NativeFailure('vault_denied')),
        operation: NativeOperation.phrase,
      );
      expect(result, isA<NativeFailed<void>>());
      expect(result.protectedReadReturn, ProtectedReadReturn.returned);
      expect(
        NativeFailureInfo((result as NativeFailed).failure).scope,
        NativeFaultScope.operation,
      );
    },
  );

  test('unsupported protected reads are not admitted', () async {
    for (final (code, operation) in [
      ('phrase_not_supported', NativeOperation.phrase),
      ('passphrase_not_supported', NativeOperation.passphrase),
    ]) {
      final result = await NativeOutcome.capture<void>(
        () => Future.error(NativeFailure(code)),
        operation: operation,
      );
      expect(result, isA<NativeFailed<void>>());
      expect(result.protectedReadReturn, ProtectedReadReturn.notAdmitted);
    }
  });

  test('removed OS-auth replies are unknown and cannot prove cleanup', () {
    for (final code in [
      'vault_authentication_required',
      'vault_authentication_failed',
      'vault_authentication_locked',
      'vault_authentication_timeout',
      'vault_authentication_unavailable',
      'vault_authentication_cancelled',
    ]) {
      for (final operation in NativeOperation.values) {
        final raw = NativeFailureInfo(NativeFailure(code));
        expect(raw.kind, NativeFailureKind.unknown);
        expect(raw.terminalFor(operation), isFalse);
        final failure = NativeFailureInfo.fromPlatform(
          PlatformException(code: code),
          operation,
        );
        expect(failure.code, NativeFailureInfo.unavailableCode(operation));
      }
      expect(
        VaultInspectionCode.fromFailure(code),
        VaultInspectionCode.channelUnavailable,
      );
    }
  });

  test(
    'storage and custody failures retain their distinct scope and diagnostics',
    () {
      for (final code in ['vault_storage', 'vault_custody_corrupt']) {
        final failure = NativeFailureInfo.fromPlatform(
          PlatformException(
            code: code,
            details: {
              'version': 1,
              'phase': 'protected-attributes',
              'reason': 'IOS-A03',
            },
          ),
          NativeOperation.inventory,
        );
        expect(failure.code, code);
        expect(failure.diagnostic?.reason, 'IOS-A03');
        expect(NativeFailureInfo(failure).deferred, isFalse);
        expect(
          NativeFailureInfo(failure).scope,
          code == 'vault_storage'
              ? NativeFaultScope.storage
              : NativeFaultScope.custody,
        );
        if (code == 'vault_custody_corrupt') {
          expect(failure, isA<CustodyFault>());
        }
      }
    },
  );

  test(
    'malformed or unknown replies never prove cleanup or become transient',
    () {
      final failure = NativeFailureInfo.fromPlatform(
        PlatformException(
          code: 'provider-specific-secret-error',
          details: {'secret': 'discard'},
        ),
        NativeOperation.phrase,
      );
      expect(failure.code, 'phrase_unavailable');
      expect(failure.diagnostic, isNull);
      expect(NativeFailureInfo(failure).terminal, isFalse);
      expect(NativeFailureInfo(failure).deferred, isFalse);
    },
  );
}
