enum PrivateOperationKind {
  network,
  qrPreference,
  experimentalPreference,
  recovery,
  phrase,
  passphrase,
  account,
  request,
  address,
  unifiedScan,
  retirement,
  walletLock,
  passcodeChange,
  vaultBiometrics,
  vaultSigningSettings,
}

enum PrivateOperationPhase { opening, nativeOwned, closing, settled }

enum PrivateCloseOutcome { released, retainedResponse, failed }

/// A presentation lease does not replace or grant a native custody lease.
final class PrivateOperationLease {
  PrivateOperationLease._(this._kind, this.generation);
  PrivateOperationKind _kind;
  PrivateOperationKind get kind => _kind;
  final int generation;
  PrivateOperationPhase _phase = PrivateOperationPhase.opening;
  PrivateOperationPhase get phase => _phase;
}

final class PrivateOperationOwner {
  int _generation = 0;
  PrivateOperationLease? _current;
  bool _cleanupFailed = false;
  PrivateOperationLease? get current => _current;
  bool get isIdle => _current == null;

  PrivateOperationLease? open(PrivateOperationKind kind) {
    if (!isIdle || _cleanupFailed) return null;
    return _current = PrivateOperationLease._(kind, ++_generation);
  }

  bool owns(PrivateOperationLease? lease) =>
      lease != null && identical(_current, lease);

  bool isKind(PrivateOperationKind kind) => _current?.kind == kind;

  bool enterNative(PrivateOperationLease lease) {
    if (!owns(lease) || lease.phase != PrivateOperationPhase.opening) {
      return false;
    }
    lease._phase = PrivateOperationPhase.nativeOwned;
    return true;
  }

  bool transferUnified(
    PrivateOperationLease lease,
    PrivateOperationKind selected,
  ) {
    if (!owns(lease) ||
        lease.phase != PrivateOperationPhase.nativeOwned ||
        lease.kind != PrivateOperationKind.unifiedScan ||
        !const {
          PrivateOperationKind.request,
          PrivateOperationKind.address,
        }.contains(selected)) {
      return false;
    }
    lease._kind = selected;
    return true;
  }

  bool close(PrivateOperationLease lease) {
    if (!owns(lease)) return false;
    lease._phase = PrivateOperationPhase.closing;
    return true;
  }

  bool settle(PrivateOperationLease lease, PrivateCloseOutcome outcome) {
    if (!owns(lease)) return false;
    // Even a retained response settles presentation; its logical session is
    // still native-owned and must use exact retirement before another action.
    lease._phase = PrivateOperationPhase.settled;
    _current = null;
    if (outcome == PrivateCloseOutcome.failed) _cleanupFailed = true;
    return true;
  }

  /// Call only when the controller clears its native cleanup fault.
  void resetCleanupFailure() => _cleanupFailed = false;
}
