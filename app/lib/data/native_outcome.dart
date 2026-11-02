import 'package:flutter/services.dart';

import 'custody_fault.dart';
import 'native_service.dart';
import 'native_support_diagnostic.dart';

enum NativeOperation { inventory, phrase, passphrase, account, recovery }

enum NativeFaultScope { operation, storage, custody }

enum ProtectedReadReturn {
  notAttempted,
  notAdmitted,
  pending,
  returned;

  bool get requiresObservation => this == pending || this == returned;
}

enum NativeFailureKind {
  busy,
  inactive,
  cancelled,
  denied,
  expired,
  authenticationRequired,
  authenticationFailed,
  authenticationLocked,
  authenticationTimeout,
  authenticationUnavailable,
  networkMismatch,
  storage,
  custodyMissing,
  custodyCorrupt,
  invalidInventory,
  unavailable,
  refused,
  unknown,
}

/// The single interpretation of native failure codes. A deferred result proves
/// only non-admission/observation unavailability, never permission to replay an
/// admitted protected operation.
final class NativeFailureInfo {
  const NativeFailureInfo(this.failure);

  final NativeFailure failure;

  NativeFailureKind get kind => switch (failure.code) {
    'vault_busy' || 'busy' => NativeFailureKind.busy,
    'vault_inactive' || 'inactive' => NativeFailureKind.inactive,
    'vault_cancelled' || 'cancelled' => NativeFailureKind.cancelled,
    'vault_denied' || 'denied' => NativeFailureKind.denied,
    'vault_expired' || 'expired' => NativeFailureKind.expired,
    'vault_authentication_required' => NativeFailureKind.authenticationRequired,
    'vault_authentication_cancelled' => NativeFailureKind.cancelled,
    'vault_authentication_failed' => NativeFailureKind.authenticationFailed,
    'vault_authentication_locked' => NativeFailureKind.authenticationLocked,
    'vault_authentication_timeout' => NativeFailureKind.authenticationTimeout,
    'vault_authentication_unavailable' =>
      NativeFailureKind.authenticationUnavailable,
    'vault_network_mismatch' => NativeFailureKind.networkMismatch,
    'vault_storage' || 'storage' => NativeFailureKind.storage,
    'vault_custody_missing' => NativeFailureKind.custodyMissing,
    'vault_custody_corrupt' => NativeFailureKind.custodyCorrupt,
    'invalid_vault_inventory' => NativeFailureKind.invalidInventory,
    'vault_unavailable' => NativeFailureKind.unavailable,
    'invalid_argument' ||
    'vault_native' ||
    'vault_already_exists' ||
    'vault_missing' ||
    'vault_corrupt' ||
    'vault_not_empty' => NativeFailureKind.refused,
    _ => NativeFailureKind.unknown,
  };

  bool get deferred =>
      kind == NativeFailureKind.busy || kind == NativeFailureKind.inactive;

  bool get cancelled => kind == NativeFailureKind.cancelled;

  NativeFaultScope get scope => switch (kind) {
    NativeFailureKind.storage => NativeFaultScope.storage,
    NativeFailureKind.custodyMissing ||
    NativeFailureKind.custodyCorrupt => NativeFaultScope.custody,
    _ => NativeFaultScope.operation,
  };

  /// Known terminal replies are emitted after native retirement. Unknown or
  /// malformed replies still require exact cancellation before proceeding.
  bool get terminal => kind != NativeFailureKind.unknown;

  bool terminalFor(NativeOperation operation) => switch (kind) {
    NativeFailureKind.unknown => false,
    NativeFailureKind.authenticationRequired ||
    NativeFailureKind.networkMismatch ||
    NativeFailureKind.invalidInventory =>
      operation == NativeOperation.inventory,
    NativeFailureKind.refused
        when !const {
          'invalid_argument',
          'vault_native',
        }.contains(failure.code) =>
      operation == NativeOperation.recovery,
    NativeFailureKind.refused when failure.code == 'vault_native' =>
      operation != NativeOperation.inventory,
    _ => true,
  };

  bool get protectedReadMayHaveOccurred => !deferred;

  static NativeFailure fromPlatform(
    PlatformException error,
    NativeOperation operation,
  ) {
    final diagnostic = NativeSupportDiagnostic.tryParse(error.details);
    final custody = CustodyFault.fromCode(error.code, diagnostic: diagnostic);
    if (custody != null) return custody;
    final candidate = NativeFailure(error.code, diagnostic: diagnostic);
    final knownWire =
        error.code.startsWith('vault_') ||
        error.code == 'invalid_argument' ||
        error.code == 'invalid_vault_inventory';
    return knownWire && NativeFailureInfo(candidate).terminalFor(operation)
        ? candidate
        : NativeFailure(unavailableCode(operation), diagnostic: diagnostic);
  }

  static String unavailableCode(NativeOperation operation) =>
      switch (operation) {
        NativeOperation.inventory => 'vault_inventory_unavailable',
        NativeOperation.phrase => 'phrase_unavailable',
        NativeOperation.passphrase => 'passphrase_unavailable',
        NativeOperation.account => 'account_unavailable',
        NativeOperation.recovery => 'recovery_unavailable',
      };
}

sealed class NativeOutcome<T> {
  const NativeOutcome();

  ProtectedReadReturn get protectedReadReturn => switch (this) {
    NativeDeferred<T>() => ProtectedReadReturn.notAdmitted,
    NativeFailed<T>(
      failure: NativeFailure(
        code: 'phrase_not_supported' || 'passphrase_not_supported',
      ),
    ) =>
      ProtectedReadReturn.notAdmitted,
    _ => ProtectedReadReturn.returned,
  };

  T get valueOrThrow => switch (this) {
    NativeCompleted<T>(:final value) => value,
    NativeDeferred<T>(:final failure) ||
    NativeCancelled<T>(:final failure) ||
    NativeFailed<T>(:final failure) => throw failure,
  };

  static Future<NativeOutcome<T>> capture<T>(
    Future<T> Function() action, {
    required NativeOperation operation,
  }) async {
    try {
      return NativeCompleted(await action());
    } catch (error) {
      final failure = error is NativeFailure
          ? error
          : NativeFailure(NativeFailureInfo.unavailableCode(operation));
      final info = NativeFailureInfo(failure);
      if (info.deferred) return NativeDeferred(failure);
      if (info.cancelled) return NativeCancelled(failure);
      return NativeFailed(failure, info.scope);
    }
  }
}

final class NativeCompleted<T> extends NativeOutcome<T> {
  const NativeCompleted(this.value);
  final T value;
}

final class NativeDeferred<T> extends NativeOutcome<T> {
  const NativeDeferred(this.failure);
  final NativeFailure failure;
}

final class NativeCancelled<T> extends NativeOutcome<T> {
  const NativeCancelled(this.failure);
  final NativeFailure failure;
}

final class NativeFailed<T> extends NativeOutcome<T> {
  const NativeFailed(this.failure, this.scope);
  final NativeFailure failure;
  final NativeFaultScope scope;
}
