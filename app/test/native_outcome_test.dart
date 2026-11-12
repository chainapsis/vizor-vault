import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_outcome.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/vault_problem.dart';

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
        expect(
          NativeFailureInfo(NativeFailure(code)).protectedReadMayHaveOccurred,
          isFalse,
        );
      }
      final result = await NativeOutcome.capture<void>(
        () => Future.error(const NativeFailure('vault_denied')),
        operation: NativeOperation.phrase,
      );
      expect(result, isA<NativeFailed<void>>());
      expect((result as NativeFailed).scope, NativeFaultScope.operation);
    },
  );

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

  test('wallet entry uses the approved wallet-passcode title', () {
    final problem = VaultProblem.observation(VaultProblemKind.passcodeRequired);
    expect(
      ModelCopy.vaultProblemTitle(problem),
      'Enter this wallet’s passcode',
    );
    expect(ModelCopy.vaultProblemDescription(problem), isEmpty);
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
