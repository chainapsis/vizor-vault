enum PrivateOperationKind {
  network,
  qrPreference,
  recovery,
  phrase,
  passphrase,
  account,
  request,
  address,
  retirement,
}

enum PrivateOperationPhase { opening, nativeOwned, closing, settled }

enum PrivateCloseOutcome { released, retainedResponse, failed }

/// A presentation lease does not replace or grant a native custody lease.
final class PrivateOperationLease {
  PrivateOperationLease._(this.kind, this.generation);
  final PrivateOperationKind kind;
  final int generation;
  PrivateOperationPhase _phase = PrivateOperationPhase.opening;
  PrivateOperationPhase get phase => _phase;
}

final class PrivateOperationOwner {
  int _generation = 0;
  PrivateOperationLease? _current;
  PrivateOperationLease? get current => _current;
  bool get isIdle => _current == null;

  PrivateOperationLease? open(PrivateOperationKind kind) {
    if (!isIdle) return null;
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
    return true;
  }
}
