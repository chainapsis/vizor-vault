import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_outcome.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';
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

  test('authentication outcomes retain retry reasons without becoming custody faults', () async {
    for (final (code, kind, inspection) in [
      (
        'vault_authentication_failed',
        NativeFailureKind.authenticationFailed,
        VaultInspectionCode.authenticationFailed,
      ),
      (
        'vault_authentication_locked',
        NativeFailureKind.authenticationLocked,
        VaultInspectionCode.authenticationLocked,
      ),
      (
        'vault_authentication_timeout',
        NativeFailureKind.authenticationTimeout,
        VaultInspectionCode.authenticationTimeout,
      ),
      (
        'vault_authentication_unavailable',
        NativeFailureKind.authenticationUnavailable,
        VaultInspectionCode.authenticationUnavailable,
      ),
    ]) {
      for (final operation in NativeOperation.values) {
        final failure = NativeFailureInfo.fromPlatform(
          PlatformException(code: code, message: 'private provider detail'),
          operation,
        );
        final info = NativeFailureInfo(failure);
        expect(failure.code, code);
        expect(info.kind, kind);
        expect(info.scope, NativeFaultScope.operation);
        expect(info.terminalFor(operation), isTrue);
        expect(info.deferred, isFalse);
        final outcome = await NativeOutcome.capture<void>(
          () => Future.error(failure),
          operation: operation,
        );
        expect(outcome, isA<NativeFailed<void>>());
      }
      expect(VaultInspectionCode.fromFailure(code), inspection);
    }
    final cancelled = await NativeOutcome.capture<void>(
      () => Future.error(const NativeFailure('vault_authentication_cancelled')),
      operation: NativeOperation.inventory,
    );
    expect(cancelled, isA<NativeCancelled<void>>());
  });

  test(
    'unlock status body keeps the exact retryable authentication reason',
    () {
      for (final (inspection, code, message) in [
        (
          VaultInspectionCode.authenticationFailed,
          'vault_authentication_failed',
          AppMessage.authenticationFailed,
        ),
        (
          VaultInspectionCode.authenticationLocked,
          'vault_authentication_locked',
          AppMessage.authenticationLocked,
        ),
        (
          VaultInspectionCode.authenticationTimeout,
          'vault_authentication_timeout',
          AppMessage.authenticationTimeout,
        ),
        (
          VaultInspectionCode.authenticationUnavailable,
          'vault_authentication_unavailable',
          AppMessage.authenticationUnavailable,
        ),
      ]) {
        for (final problem in [
          VaultProblem.observation(
            VaultProblemKind.authenticationRequired,
            inspectionCode: inspection,
          ),
          VaultProblem.observation(
            VaultProblemKind.authenticationRequired,
            entryInspectionCode: code,
          ),
        ]) {
          expect(
            ModelCopy.vaultProblemDescription(problem),
            AppCopy.message(message),
          );
        }
      }
    },
  );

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
