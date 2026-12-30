part of 'app_controller.dart';

enum _ScanExit {
  unified(AppEvent.closeUnifiedScan, AppMessage.unifiedScanCleanup),
  address(AppEvent.closeAddress, AppMessage.addressCleanup),
  request(AppEvent.closeRequest, AppMessage.sharedRequestCleanup);

  const _ScanExit(this.event, this.cleanupMessage);
  final AppEvent event;
  final AppMessage cleanupMessage;
}

/// Coordinates scanner handoffs and route exits with the shared session.
final class _ScanRoutes {
  _ScanRoutes(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  int _seenSigningReadSerial = 0;
  int _seenBiometricPolicyChangeSerial = 0;

  PreparedUnifiedSelection _prepareUnifiedSelection(
    UnifiedScanSelection selection,
  ) {
    final lease = _app._privateOwner.current;
    final route = _app._state.stamp;
    if (_app._disposed ||
        _app.stage != AppStage.unifiedScan ||
        lease == null ||
        lease.kind != PrivateOperationKind.unifiedScan ||
        lease.phase != PrivateOperationPhase.nativeOwned ||
        !_app._privateOwner.owns(lease)) {
      throw const NativeFailure('invalid_unified_scan_selection');
    }

    void transfer(AppEvent event, PrivateOperationKind kind) {
      if (_app._disposed ||
          _app._state.stamp != route ||
          _app.stage != AppStage.unifiedScan ||
          !_app._privateOwner.owns(lease) ||
          lease.kind != PrivateOperationKind.unifiedScan ||
          lease.phase != PrivateOperationPhase.nativeOwned) {
        throw const NativeFailure('invalid_unified_scan_selection');
      }
      if (!_app._privateOwner.transferUnified(lease, kind) ||
          !_app._dispatch(event, from: route)) {
        throw const NativeFailure('invalid_unified_scan_selection');
      }
    }

    return _app._scanHandoff.prepareSelection(
      selection,
      transfer: (kind) => transfer(switch (kind) {
        PrivateOperationKind.request => AppEvent.selectUnifiedRequest,
        PrivateOperationKind.address => AppEvent.selectUnifiedAddress,
        _ => throw const NativeFailure('invalid_unified_scan_selection'),
      }, kind),
      onCommitted: _notify,
    );
  }

  AppRouteStamp? _receiveScanRoute;
  bool get scanningFromReceiveAddress => _app._state.stamp == _receiveScanRoute;

  Future<void> openUnifiedScan({
    UnifiedScanPurpose purpose = UnifiedScanPurpose.any,
    AppRouteStamp? fromReceiveAddress,
  }) async {
    if (fromReceiveAddress == null
        ? _app.stage != AppStage.shell
        : fromReceiveAddress != _app._state.stamp ||
              _app.stage != AppStage.accountReveal ||
              !_app.showingReceiveAddress ||
              purpose != UnifiedScanPurpose.address) {
      return;
    }
    if (_app.homeConnectionBlocked ||
        _app.busy ||
        !_app.hasLockedVault ||
        !_app.hasViewingContext ||
        _app._setupCleanupFault ||
        _app.requests.hasOwner ||
        _app.addresses.hasOwner ||
        !_app.unified.canStart) {
      return;
    }
    final lease = _app._beginOperation(PrivateOperationKind.unifiedScan);
    if (lease == null) return;
    if (!_app._dispatch(
      fromReceiveAddress == null
          ? AppEvent.openUnifiedScan
          : AppEvent.checkFromReceiveAddress,
      from: fromReceiveAddress,
    )) {
      _app._settleOperation(lease, PrivateCloseOutcome.released);
      return;
    }
    _receiveScanRoute = fromReceiveAddress == null ? null : _app._state.stamp;
    _clearUnifiedScanFailure();
    _app._newPrivateRoute();
    _notify();
    await _app.unified.start(purpose: purpose);
  }

  Future<void> _awaitPresentationExit(
    Future<void> Function() afterHidden,
  ) async {
    try {
      await afterHidden().timeout(VaultMotion.scanCardExit);
    } catch (_) {
      // Native close, hidden acknowledgement and owner settlement succeeded
      // before this presentation-only hook. A failed/disposed/muted animation
      // must not strand the retired operation or change its native outcome.
    }
  }

  ScanCloseAttempt _beginScanClose(AppRouteStamp route, _ScanExit exit) {
    final lease = _app._privateOwner.current;
    if (lease != null) _app._privateOwner.close(lease);
    final epoch = ++_app._navigationEpoch;
    return ScanCloseAttempt(
      settle: (outcome) {
        if (exit != _ScanExit.unified || _app._privateOwner.owns(lease)) {
          _app._settleOperation(lease, outcome);
        }
      },
      isCurrent: () => !_app._disposed && epoch == _app._navigationEpoch,
      failed: () {
        switch (exit) {
          case _ScanExit.unified:
            _app._setupCleanupFault = true;
          case _ScanExit.address:
            _app._setupCleanupFault |= _app.addresses.hasCleanupFault;
          case _ScanExit.request:
            _app._setupCleanupFault |= _app.requests.hasCleanupFault;
        }
        _app.recoveryMessage = exit.cleanupMessage;
        _app._dispatch(AppEvent.storageFault);
      },
      closeRoute: () => _app._dispatch(exit.event, from: route),
      publish: _notify,
      drain: exit == _ScanExit.unified
          ? () async {
              if (_app._inventoryReads.foregroundDeferred) {
                await _app._inventoryReads.drain(routeExit: true);
              }
            }
          : () => _app._inventoryReads.drain(routeExit: true),
    );
  }

  Future<void> closeUnifiedScan({Future<void> Function()? afterHidden}) async {
    if (_app.stage != AppStage.unifiedScan) return;
    final route = _app._state.stamp;
    await _app._scanHandoff.closeUnified(
      route: route,
      closePresentation: _app.unified.closePresentation,
      afterHidden: afterHidden,
      awaitExit: _awaitPresentationExit,
      beginClose: () => _beginScanClose(route, _ScanExit.unified),
    );
  }

  bool get _canStartRequest =>
      _app.isActive &&
      !_app.homeConnectionBlocked &&
      !_app.busy &&
      _app.hasLockedVault &&
      _app.hasViewingContext &&
      !_app._setupCleanupFault &&
      _app.requests.canStart;

  Future<void> openRequestReview() async {
    if (_app.stage != AppStage.shell || !_canStartRequest) return;
    final lease = _app._beginOperation(PrivateOperationKind.request);
    if (lease == null) return;
    _app._newPrivateRoute();
    _app._dispatch(AppEvent.openRequest);
    _notify();
    await _app.requests.start();
  }

  // Cleanup can release the lease before the exit animation leaves this route.
  AppRouteStamp? _exitingRequest;

  Future<void> retryRequestScan(AppRouteStamp route) async {
    if (route.stage != AppStage.requestReview ||
        route != _app._state.stamp ||
        route == _exitingRequest ||
        !_canStartRequest ||
        _app.addresses.hasOwner ||
        _app.unified.hasOwner) {
      return;
    }
    // Permission failures keep the lease. A settled scan releases it even
    // when its refusal and retry action remain on the same route.
    final lease =
        _app._privateOwner.current ??
        _app._beginOperation(PrivateOperationKind.request);
    if (lease == null ||
        lease.kind != PrivateOperationKind.request ||
        lease.phase != PrivateOperationPhase.nativeOwned ||
        !_app._operationIsCurrent(lease)) {
      return;
    }
    await _app.requests.start();
  }

  Future<void> hideRequestResponse({
    bool completedNormally = true,
    Future<void> Function()? afterHidden,
  }) async {
    if (_app._disposed || _app.stage != AppStage.requestReview) return;
    final route = _app._state.stamp;
    _exitingRequest = route;
    final lease = _app._privateOwner.current;
    if (lease != null) _app._privateOwner.close(lease);
    final epoch = ++_app._navigationEpoch;
    final outcome = await _app.requests.finishResponsePresentation(
      completedNormally: completedNormally,
    );
    _app._settleOperation(lease, outcome);
    if (_app._disposed || epoch != _app._navigationEpoch) return;
    if (outcome == PrivateCloseOutcome.failed) {
      _app._setupCleanupFault |= _app.requests.hasCleanupFault;
      _app.recoveryMessage = AppMessage.sharedRequestCleanup;
      _app._dispatch(AppEvent.storageFault);
    } else {
      if (afterHidden != null) {
        await _awaitPresentationExit(afterHidden);
        if (_app._disposed || epoch != _app._navigationEpoch) return;
      }
      _app._dispatch(AppEvent.closeRequest, from: route);
    }
    _notify();
    await _app._inventoryReads.drain(routeExit: true);
  }

  Future<void> completeRequestResponse({
    Future<void> Function()? afterHidden,
  }) => hideRequestResponse(afterHidden: afterHidden);

  Future<void> redisplayRequestResponse() async {
    if (_app.busy ||
        !_app.hasLockedVault ||
        !_app.hasViewingContext ||
        _app.stage != AppStage.requestReview ||
        _app._setupCleanupFault ||
        !_app.requests.canRedisplayResponse) {
      return;
    }
    await _app.requests.redisplayResponse();
  }

  void openAddressCheck() {
    if (_app.homeConnectionBlocked ||
        _app.busy ||
        !_app.hasLockedVault ||
        !_app.hasViewingContext ||
        _app.stage != AppStage.shell ||
        _app._setupCleanupFault ||
        _app.addresses.hasOwner) {
      return;
    }
    if (_app.requests.hasOwner) {
      unawaited(_app._retireSigningOwnerThen(openAddressCheck));
      return;
    }
    final lease = _app._beginOperation(PrivateOperationKind.address);
    if (lease == null) return;
    _app._newPrivateRoute();
    _app._dispatch(AppEvent.openAddress);
    _notify();
  }

  Future<void> closeAddressCheck() async {
    if (_app.stage != AppStage.addressCheck) return;
    final route = _app._state.stamp;
    await _app._scanHandoff.closeAddress(
      beginClose: () => _beginScanClose(route, _ScanExit.address),
    );
  }

  Future<void> closeRequestReview({
    Future<void> Function()? afterHidden,
  }) async {
    if (_app.stage != AppStage.requestReview) return;
    final route = _app._state.stamp;
    _exitingRequest = route;
    await _app._scanHandoff.closeRequest(
      afterHidden: afterHidden,
      awaitExit: _awaitPresentationExit,
      beginClose: () => _beginScanClose(route, _ScanExit.request),
    );
  }

  void _forwardSignerChange() {
    if (_app._disposed) return;
    if (_seenBiometricPolicyChangeSerial !=
        _app.requests.biometricPolicyChangeSerial) {
      _seenBiometricPolicyChangeSerial =
          _app.requests.biometricPolicyChangeSerial;
      _app._walletSettings.advanceSecurityRevision();
    }
    if (_seenSigningReadSerial != _app.requests.protectedReadSerial) {
      _seenSigningReadSerial = _app.requests.protectedReadSerial;
      _app._inventoryReads.queueProtectedReadReturn();
    }
    final lease = _app._privateOwner.current;
    final outcome = switch (lease?.kind) {
      PrivateOperationKind.request => _app.requests.settledOutcome,
      PrivateOperationKind.address => _app.addresses.settledOutcome,
      _ => null,
    };
    if (outcome != null) _app._settleOperation(lease, outcome);
    if (outcome != null) _app.unified.selectedOperationSettled();
    if (_app.requests.hasOwner || _app.addresses.hasOwner) {
      _app._consumeSetupCompletedMessage();
    }
    _app._blockAfterCleanup();
    _notify();
  }

  void _forwardUnifiedChange() {
    if (_app._disposed) return;
    final lease = _app._privateOwner.current;
    final outcome = _app.unified.settledOutcome;
    if (lease?.kind == PrivateOperationKind.unifiedScan && outcome != null) {
      final route = _app._state.stamp;
      _app._settleOperation(lease, outcome);
      final settlement = _app._scanHandoff.observeSettlement(
        outcome,
        onScanRoute: _app.stage == AppStage.unifiedScan,
      );
      if (settlement == ScanSettlement.cleanupFailed) {
        _app._setupCleanupFault = true;
        _app.recoveryMessage = AppMessage.unifiedScanCleanup;
        _app._dispatch(AppEvent.storageFault, from: route);
      } else if (settlement == ScanSettlement.released ||
          settlement == ScanSettlement.contextRefused) {
        if (settlement == ScanSettlement.contextRefused) {
          unawaited(_app._refreshContextAfterRefusal());
        }
        if (!_app._scanHandoff.suppressesAutomaticExit(route)) {
          _app._dispatch(AppEvent.closeUnifiedScan, from: route);
        }
      }
    }
    _app._blockAfterCleanup();
    _notify();
  }

  void _clearUnifiedScanFailure() {
    _app._scanHandoff.clearFailure();
  }

  /// Dismisses the completed scan diagnostic shown on Home.
  void dismissUnifiedScanFailure() {
    if (_app._unifiedScanFailureNotice == null) return;
    _clearUnifiedScanFailure();
    _notify();
  }
}
