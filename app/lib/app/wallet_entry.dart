part of 'app_controller.dart';

/// Owns explicit lock, failure retry and network re-entry through the shared lease.
final class _WalletEntry {
  _WalletEntry(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  bool get networkBusy =>
      _app._privateOwner.isKind(PrivateOperationKind.network);
  String? _networkOperationId;
  bool networkSwitchFailed = false;

  bool get canSwitchNetwork =>
      _app._networkVerified &&
      _app.canManageWallet &&
      _app.hasViewingContext &&
      !_app.hasPassphraseWallet &&
      !_app.requests.hasOwner &&
      !_app.unified.hasOwner;

  Future<String?> captureNetworkEdit() =>
      _app._network is PlatformSignerNetworkClient
      ? WalletSelectionController.capture()
      : Future.value(null);

  /// Selects one process network under the existing native activation owner.
  Future<void> switchNetwork(
    bool testnet, {
    String? session,
    int? presentationEpoch,
  }) async {
    if (presentationEpoch != null &&
        presentationEpoch != _app._walletEntryEpoch) {
      return;
    }
    final target = testnet ? 2 : 1;
    if (!canSwitchNetwork || target == signerNetworkState.network) return;
    final lease = _app._beginOperation(PrivateOperationKind.network);
    if (lease == null) return;
    final route = _app._state.stamp;
    final operation = newPrivateOperationId();
    _networkOperationId = operation;
    networkSwitchFailed = false;
    _app.displayOwner.discardSettingsName();
    _app.sessionProjection.invalidateObservation();
    _app.sessionProjection.finishObservationBusy();
    _notify();
    var committed = false;
    try {
      final selected = await _app._network.switchTo(target, session: session);
      committed = true;
      if (!_app._active && !_app._disposed) {
        await (_app._resume ??= Completer<void>()).future;
      }
      if (_app._disposed ||
          !_app._operationIsCurrent(lease) ||
          _networkOperationId != operation) {
        return;
      }
      if (selected.network != target || route != _app._state.stamp) {
        throw const NativeFailure('vault_network_mismatch');
      }
      // Native publication is complete. Old presentation state can now retire.
      _app.displayOwner.invalidate();
      _app._ownCustodyFault = null;
      _app.sessionProjection.clearEntryInspectionDiagnostics();
      _app.sessionProjection.clearEstablishedObservation();
      _app.sessionProjection.clearEstablishedMismatch();
      _app.sessionProjection.clearAuthenticationRequirement();
      _app._expectedCreatedProfile = null;
      _app._setupCleanupFault = false;
      _app._privateOwner.resetCleanupFailure();
      _app._clearUnifiedScanFailure();
      _app.recoveryMessage = null;
      _app.phraseMessage = null;
      _app.passphraseMessage = null;
      _app.walletSecurityMessage = null;
      _app._inventoryReads.resetColdEntry();
      _app._networkVerified = true;
      // The network owner still fences actions. Keep this same vault's public
      // presentation until the target inventory/context is observed atomically.
      late final VaultInventory observed;
      try {
        observed = await _app._vault.inventory();
      } on NativeFailure catch (failure) {
        if (!NativeFailureInfo(failure).deferred) rethrow;
        // Only the public target observation may be retried. Never repeat
        // the committed network mutation or its authorization.
        if (!_app._active && !_app._disposed) {
          await (_app._resume ??= Completer<void>()).future;
        }
        if (_app._disposed ||
            !_app._operationIsCurrent(lease) ||
            route != _app._state.stamp) {
          return;
        }
        try {
          observed = await _app._vault.inventory();
        } on NativeFailure catch (retry) {
          if (!NativeFailureInfo(retry).deferred) rethrow;
          if (!_app._disposed &&
              _app._operationIsCurrent(lease) &&
              route == _app._state.stamp) {
            _app._inventoryReads.queueColdEntry();
          }
          return;
        }
      }
      if (_app._disposed ||
          !_app._operationIsCurrent(lease) ||
          route != _app._state.stamp) {
        return;
      }
      _app.sessionProjection.recordInventoryObservation(observed);
      if (observed.state == VaultState.empty) {
        _app._dispatch(AppEvent.networkEmpty);
      } else if (observed.state == VaultState.locked) {
        _app.sessionProjection.recordEstablishedProfile(observed.profile);
        if (_app._disposed ||
            !_app._operationIsCurrent(lease) ||
            route != _app._state.stamp) {
          return;
        }
        if (_app._walletContext != WalletContextKind.base &&
            _app._walletContext != WalletContextKind.passphrase) {
          throw const NativeFailure('vault_unavailable');
        }
        _app._dispatch(AppEvent.inventoryReady);
      } else {
        _app._dispatch(AppEvent.storageFault);
      }
    } on NativeFailure catch (failure) {
      if (!_app._disposed && _app._operationIsCurrent(lease)) {
        networkSwitchFailed = failure.code != 'vault_cancelled';
      }
      if (!_app._disposed &&
          _app._operationIsCurrent(lease) &&
          (committed ||
              failure is NetworkActivationUncertain ||
              const {
                NativeFailureKind.custodyMissing,
                NativeFailureKind.custodyCorrupt,
                NativeFailureKind.storage,
                NativeFailureKind.networkMismatch,
              }.contains(NativeFailureInfo(failure).kind))) {
        if (failure is NetworkActivationUncertain) {
          _app._networkVerified = false;
        }
        if (committed || failure is NetworkActivationUncertain) {
          _app.sessionProjection.clearInventory();
          _app.displayOwner.invalidate();
        }
        _app._ownCustodyFault = CustodyFault.fromCode(
          failure.code,
          diagnostic: failure.diagnostic,
        );
        _app.sessionProjection.recordEntryInspectionFailure(failure);
        _app._dispatch(AppEvent.storageFault);
      }
    } finally {
      if (_networkOperationId == operation) {
        _networkOperationId = null;
      }
      _app._settleOperation(lease, PrivateCloseOutcome.released);
      _notify();
    }
    if (!_app._disposed && _app.hasLockedVault) {
      // A cancelled biometric check can settle before its inactive OS prompt
      // returns. Public metadata reads must wait for the same foreground vault.
      final walletEpoch = _app._walletEntryEpoch;
      if (!_app._active) await (_app._resume ??= Completer<void>()).future;
      if (_app._disposed ||
          walletEpoch != _app._walletEntryEpoch ||
          !_app.hasLockedVault) {
        return;
      }
      await _app._loadPresentationForVerifiedVault();
    }
  }

  bool _explicitLockPresentation = false;

  /// Public input chrome only; the command still needs native admission.
  bool get preparingExplicitLock =>
      _explicitLockPresentation &&
      _app._active &&
      _app.stage == AppStage.loading &&
      !_app.privacyLockFailure;

  Future<void> inspectStorage() =>
      _app._selectionDraining || _app.privacyLockFailure
      ? lockAndEnterWallet()
      : _app._inventoryReads.inspect();

  bool _failureRetryInFlight = false;
  bool _failureRetryFailed = false;
  bool get failureRetryFailed => _failureRetryFailed;
  // After confirmed Lock, the existing native-admitted fresh entry owns input.
  // Keep the public checking frame until that entry starts, never over it.
  bool get failureRetryChecking =>
      _failureRetryInFlight && !_app._inventoryReads.authenticating;
  bool get canRetryFailure =>
      !_app._disposed &&
      _app._active &&
      _app.privacyLockFailure &&
      !_failureRetryInFlight &&
      !_failureRetryFailed &&
      !_app.walletEntryBusy &&
      !_app.inventoryBusy &&
      _app._privateOwner.isIdle;

  Future<void> retryFailure() async {
    if (!canRetryFailure) return;
    final previousEntryFailure = _app._entryInspectionFailure;
    _failureRetryInFlight = true;
    _notify();
    try {
      await inspectStorage();
    } finally {
      if (!_app._disposed) {
        _failureRetryInFlight = false;
        final entryCancelledThisAttempt =
            !identical(_app._entryInspectionFailure, previousEntryFailure) &&
            _app._entryInspectionFailure?.classificationCode ==
                VaultInspectionCode.inspectionCancelled;
        _failureRetryFailed =
            _app.privacyLockFailure ||
            _app._privacyUnavailable ||
            (_app.stage == AppStage.storageBlocked &&
                !entryCancelledThisAttempt);
        _notify();
      }
    }
  }

  Future<void> lockWallet() => lockAndEnterWallet(publicAction: true);

  Future<void> lockAndEnterWallet({bool publicAction = false}) async {
    if (!_app._selectionDraining &&
        !_app.privacyLockFailure &&
        !_app.hasWalletAdditionRoute &&
        !_app.canManageWallet) {
      return;
    }
    if (_app._disposed ||
        !_app._active ||
        _app.walletEntryBusy ||
        !_app._privateOwner.isIdle) {
      return;
    }
    final lease = _app._beginOperation(PrivateOperationKind.walletLock);
    if (lease == null) return;
    _app._retireWalletPresentation();
    _explicitLockPresentation = true;
    _app._dispatch(AppEvent.walletEntryClosed);
    final epoch = _app._walletEntryEpoch;
    _notify();
    // The frame optimization is optional and bounded from retirement, not
    // from eventual native admission. Cleanup and OS protection never wait on it.
    final painted = publicAction && _app.prepareExplicitLock != null
        ? Future<bool>.sync(_app.prepareExplicitLock!)
              .timeout(
                const Duration(milliseconds: 100),
                onTimeout: () => false,
              )
              .catchError((Object _) => false)
        : Future<bool>.value(false);
    var locked = false;
    try {
      // An explicit wallet switch terminally retires accepted round prefixes too.
      await _app.requests.close(terminal: true);
      await _app.addresses.close();
      await _app.unified.close();
      if (_app.requests.hasCleanupFault ||
          _app.addresses.hasCleanupFault ||
          _app.unified.hasCleanupFault) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      final sessionBeforeLock = _app._sessionRevision;
      try {
        final publicFramePainted = await painted;
        await _app._vault.lockWallet(
          publicFramePainted:
              publicFramePainted &&
              preparingExplicitLock &&
              epoch == _app._walletEntryEpoch,
        );
      } on NativeFailure catch (failure) {
        final completedNativeLock =
            _app._session?.selection == SessionSelection.locked &&
            _app._sessionRevision > sessionBeforeLock;
        final info = NativeFailureInfo(failure);
        if (!info.terminal ||
            info.scope != NativeFaultScope.operation ||
            (!completedNativeLock &&
                !(info.kind == NativeFailureKind.busy &&
                    _app._selectionDraining))) {
          rethrow;
        }
        await _app._settledSession();
      }
      if (_app._session?.selection != SessionSelection.locked ||
          _app._privacyUnavailable ||
          _app._sessionLockFailed) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      locked = true;
      if (_app._disposed || epoch != _app._walletEntryEpoch) return;
      _app._inventoryReads.expectEmptyInspection(epoch);
      if (!_app._active) return;
      _app.requests.acceptVerifiedWalletLock();
      await _app._vault.verifyNetwork();
      if (_app._disposed || !_app._active || epoch != _app._walletEntryEpoch) {
        return;
      }
      _app.sessionProjection.clearInventory();
      _app._dispatch(AppEvent.walletEntryClosed);
      _app._inventoryReads.queueColdEntry();
    } catch (_) {
      if (!_app._disposed && epoch == _app._walletEntryEpoch) {
        // This is failed command presentation. Rust's snapshot still owns
        // whether a fence/fault exists; Retry sends a fresh native command.
        if (!locked) {
          _app._inventoryReads.clearPending();
        }
        _app.sessionProjection.requireAuthentication();
        _app._dispatch(AppEvent.storageFault);
        _app.recoveryMessage = AppMessage.custodyCleanupUncertain;
      }
    } finally {
      _app._settleOperation(lease, PrivateCloseOutcome.released);
      if (!_app._disposed) {
        _notify();
        await _app._inventoryReads.drain();
      }
    }
  }

  void clearLockPresentation() {
    _explicitLockPresentation = false;
  }
}
