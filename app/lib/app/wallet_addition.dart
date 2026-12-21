part of 'app_controller.dart';

/// Owns setup capacity, the addition transfer and cancellation before setup starts.
final class _WalletAddition {
  _WalletAddition(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  bool _additionWelcome = false;
  bool _additionIntroduction = false;
  bool get showingAdditionIntroduction =>
      _app.stage == AppStage.welcome &&
      _additionWelcome &&
      _additionIntroduction &&
      _app._walletEntryState == WalletEntryState.opened;
  bool _additionTransferInFlight = false;
  bool get preparingAdditionFromWelcome =>
      _app.stage == AppStage.welcome &&
      _additionWelcome &&
      !_additionIntroduction &&
      (_capacityBusy || _additionTransferInFlight);
  bool _additionPresentationCovered = false;
  bool _additionCancelRequested = false;
  int _additionIntentEpoch = 0;
  bool get hasWalletAdditionRoute =>
      _additionWelcome ||
      _additionTransferInFlight ||
      _app._walletEntryState == WalletEntryState.adding;
  bool _capacityBusy = false;
  int _capacityEpoch = 0;

  Future<void> addWallet() async {
    if (!_app.canManageWallet) return;
    _app._consumeSetupCompletedMessage();
    _additionWelcome = true;
    _additionIntroduction = true;
    _app.section = AppSection.home;
    _app._dispatch(AppEvent.walletSetup);
    _notify();
  }

  void continueAdditionIntroduction() {
    if (!showingAdditionIntroduction || _app.busy) return;
    _additionIntroduction = false;
    _notify();
  }

  void _backFromOpenAdditionWelcome() {
    _additionIntroduction = false;
    _additionWelcome = false;
    _app.section = AppSection.settings;
    _app._dispatch(AppEvent.walletSetupReturned);
    _notify();
  }

  Future<void> closeWalletFull() async {
    if (_app._disposed ||
        !_app._active ||
        (_app.busy &&
            !(_app._walletEntryState == WalletEntryState.adding &&
                _app._privateOwner.isIdle)) ||
        (_app.stage != AppStage.walletFull &&
            !(_app.stage == AppStage.welcome && hasWalletAdditionRoute))) {
      return;
    }
    if (_app.stage == AppStage.welcome &&
        _additionWelcome &&
        _app._walletEntryState == WalletEntryState.opened) {
      _backFromOpenAdditionWelcome();
      return;
    }
    if (_additionWelcome && _app._walletEntryState == WalletEntryState.opened) {
      _additionWelcome = false;
      _app.section = AppSection.settings;
      _app._dispatch(AppEvent.walletSetupReturned);
      _notify();
      return;
    }
    if (_app._walletEntryState == WalletEntryState.adding) {
      await _app._entry.lockAndEnterWallet();
      return;
    }
    _app.sessionProjection.recordEntryClosed();
    _app._dispatch(AppEvent.walletEntryClosed);
    _app._inventoryReads.queueColdEntry();
    await _app._inventoryReads.drain();
  }

  Future<bool> _beginSetupAddition() async {
    if (_app._walletEntryState == WalletEntryState.adding) return true;
    if (!_additionWelcome) return true; // Initial empty-store setup.
    if (_app._disposed ||
        !_app._active ||
        _app._walletEntryState != WalletEntryState.opened ||
        !_app._privateOwner.isIdle) {
      return false;
    }
    final lease = _app._beginOperation(PrivateOperationKind.walletLock);
    if (lease == null) return false;
    final intent = ++_additionIntentEpoch;
    _additionTransferInFlight = true;
    _additionPresentationCovered = true;
    _additionCancelRequested = false;
    _notify();
    bool current() =>
        !_app._disposed &&
        intent == _additionIntentEpoch &&
        !_app._privacyUnavailable &&
        !_app._sessionLockFailed &&
        _app._privateOwner.owns(lease);
    try {
      await _app.requests.close(terminal: true);
      await _app.addresses.close();
      await _app.unified.close();
      if (!current()) return false;
      if (!_app._active) throw const NativeFailure('vault_inactive');
      if (_app.requests.hasCleanupFault ||
          _app.addresses.hasCleanupFault ||
          _app.unified.hasCleanupFault) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      var publicFramePainted = false;
      if (_app._canWaitForHiddenFrame) {
        try {
          publicFramePainted =
              await (() async {
                // The first frame removes any entrance fade and makes the same
                // opaque Welcome inert. The second completes its painted frame.
                await _app._waitForHiddenFrame();
                await _app._waitForHiddenFrame();
                return true;
              })().timeout(
                const Duration(milliseconds: 100),
                onTimeout: () => false,
              );
        } catch (_) {
          publicFramePainted = false;
        }
        if (!current()) return false;
        if (!_app._active) throw const NativeFailure('vault_inactive');
        publicFramePainted = publicFramePainted && preparingAdditionFromWelcome;
      }
      // Only the opaque public Welcome paint is retained.
      // The hint never grants authority or releases an existing native cover.
      final result = await _app._vault.beginWalletAddition(
        publicFramePainted: publicFramePainted,
      );
      if (!current()) return false;
      if (!_app._active) throw const NativeFailure('vault_inactive');
      if (result == WalletAdditionResult.full) {
        // Native rechecks capacity before issuing/locking. A retirement here
        // would contradict its ACK and must never resurrect a retired wallet.
        if (_app._walletEntryState != WalletEntryState.opened ||
            !_additionWelcome) {
          throw const NativeFailure('wallet_lock_unconfirmed');
        }
        _additionTransferInFlight = false;
        _additionPresentationCovered = false;
        if (_additionCancelRequested) {
          _additionCancelRequested = false;
          _additionWelcome = false;
          _app.section = AppSection.settings;
          _app._dispatch(AppEvent.walletSetupReturned);
        } else {
          _app._dispatch(AppEvent.walletCapacityReached);
        }
        return false;
      }
      if (_app._walletEntryState != WalletEntryState.adding) {
        _app._retireWalletPresentation(forAddition: true);
        _app.sessionProjection.recordAddition();
      }
      _app.requests.acceptVerifiedWalletLock();
      return !_additionCancelRequested;
    } catch (failure) {
      if (current()) {
        await _revokeFailedSetupAddition(failure);
      }
      return false;
    } finally {
      final cancelled = current() && _additionCancelRequested;
      _app._settleOperation(lease, PrivateCloseOutcome.released);
      if (cancelled) {
        await _app._entry.lockAndEnterWallet();
      }
      if (!_app._disposed) _notify();
    }
  }

  bool _retryable(Object failure) =>
      failure is NativeFailure &&
      const {
        NativeFailureKind.busy,
        NativeFailureKind.inactive,
        NativeFailureKind.cancelled,
        NativeFailureKind.expired,
        NativeFailureKind.denied,
        NativeFailureKind.unavailable,
      }.contains(NativeFailureInfo(failure).kind);

  Future<void> _revokeFailedSetupAddition(Object failure) async {
    // The transfer may have succeeded before its result became unavailable.
    // Revoke the native one-use authority now, under the existing operation,
    // rather than relying on a later Flutter lifecycle or retry to issue Lock.
    var confirmed = false;
    try {
      await _app._vault.lockWallet();
      confirmed =
          _app._session?.selection == SessionSelection.locked &&
          !_app._privacyUnavailable &&
          !_app._sessionLockFailed;
    } catch (_) {
      // The snapshot retains the actual fence/fault; show the uncertain reply.
    }
    if (_app._disposed) return;
    _app._retireWalletPresentation();
    // An unconfirmed addition cleanup has the same retry owner as failed Lock.
    _app.sessionProjection.requireAuthentication();
    if (confirmed && _retryable(failure)) {
      // Inactive controllers defer the presentation reset to cold entry.
      if (_app.requests.canAcceptVerifiedRetirement) {
        _app.requests.acceptVerifiedWalletLock();
      }
      _app.recoveryMessage = AppMessage.walletChangeBusy;
      _app._dispatch(AppEvent.walletEntryClosed);
      _app._inventoryReads.queueColdEntry();
      return;
    }
    _app.recoveryMessage = AppMessage.custodyCleanupUncertain;
    _app._dispatch(AppEvent.storageFault);
    if (!_app._active) {
      _app._inventoryReads.queueColdEntry();
    }
  }

  void _setupAdditionRouteReady() {
    _additionTransferInFlight = false;
    _additionPresentationCovered = false;
  }

  Future<void> begin() async {
    if (_app.busy || _app.stage != AppStage.welcome) return;
    _app.retirementMessage = null;
    _app.setupMode = RecoveryMode.create;
    _app._setupConfirmations.clear();
    final available = await _checkSetupCapacity();
    if (!available || !await _beginSetupAddition()) return;
    if (_app._dispatch(AppEvent.beginSetup)) {
      _app._setupIntroductionPending = !hasWalletAdditionRoute;
      _app.recoveryMessage = null;
    }
    _setupAdditionRouteReady();
    _notify();
  }

  Future<void> beginRestore() async {
    if (_app.stage != AppStage.welcome || !_app._canEnterRestore) return;
    _app.retirementMessage = null;
    _app.recoveryMessage = null;
    _app.selectedProfile = null;
    _app.setupMode = RecoveryMode.restore;
    _app._setupConfirmations.clear();
    final available = await _checkSetupCapacity();
    if (!available ||
        _app.stage != AppStage.welcome ||
        !_app._canEnterRestore ||
        !await _beginSetupAddition()) {
      return;
    }
    ++_app._navigationEpoch;
    _app._setupIntroductionPending = !hasWalletAdditionRoute;
    _app._dispatch(AppEvent.restoreEntry);
    _setupAdditionRouteReady();
    _notify();
  }

  void continueSetupIntroduction() {
    if (_app._disposed ||
        !_app._active ||
        _app.busy ||
        _app.stage != AppStage.checklist ||
        !_app._setupIntroductionPending) {
      return;
    }
    _app._setupIntroductionPending = false;
    _notify();
  }

  Future<bool> _checkSetupCapacity() async {
    if (_app._disposed ||
        !_app._active ||
        _capacityBusy ||
        _app.stage != AppStage.welcome) {
      return false;
    }
    final route = _app._state.stamp;
    final epoch = ++_capacityEpoch;
    _capacityBusy = true;
    _notify();
    bool? full;
    Object? failure;
    try {
      full = await _app._vault.capacityReached();
    } catch (error) {
      failure = error;
    } finally {
      // Only one capacity read can be in flight. Lifecycle invalidates its
      // publication epoch, but the returning owner must still release busy.
      if (!_app._disposed && _capacityBusy) {
        _capacityBusy = false;
        _notify();
      }
    }
    final current =
        !_app._disposed &&
        _app._active &&
        epoch == _capacityEpoch &&
        _app._state.stamp == route &&
        _app.stage == AppStage.welcome;
    if (!current) return false;
    if (failure != null) {
      if (_app._walletEntryState == WalletEntryState.adding) {
        final lease = _app._beginOperation(PrivateOperationKind.walletLock);
        if (lease == null) return false;
        try {
          await _revokeFailedSetupAddition(failure);
        } finally {
          _app._settleOperation(lease, PrivateCloseOutcome.released);
        }
      } else if (_retryable(failure)) {
        _app.recoveryMessage = AppMessage.walletChangeBusy;
        // No transfer happened: temporary non-admission leaves the same open
        // selection on Welcome, so a deliberate button press may retry.
        return false;
      } else {
        _additionWelcome = false;
        _app._dispatch(AppEvent.storageFault, from: route);
      }
      _notify();
      return false;
    }
    if (full == true) {
      if (_app._walletEntryState == WalletEntryState.adding) {
        await closeWalletFull();
      } else {
        _app._dispatch(AppEvent.walletCapacityReached, from: route);
      }
      _notify();
      return false;
    }
    return full == false;
  }

  bool cancelPending() {
    if (_app.stage == AppStage.welcome &&
        _additionWelcome &&
        _capacityBusy &&
        _app._walletEntryState == WalletEntryState.opened) {
      ++_capacityEpoch;
      _backFromOpenAdditionWelcome();
      return true;
    }
    if (_additionTransferInFlight) {
      _additionCancelRequested = true;
      return true;
    }
    return false;
  }

  void invalidateCapacity() {
    ++_capacityEpoch;
  }

  bool get checkingCapacity => _capacityBusy;
  bool get transferring => _additionTransferInFlight;
  bool get covering => _additionPresentationCovered;
  bool get welcome => _additionWelcome;

  void uncover() {
    _additionPresentationCovered = false;
  }

  void returnToWelcome() {
    _additionWelcome = true;
    _additionIntroduction = false;
  }

  void retire({required bool forAddition}) {
    _additionWelcome = false;
    if (!forAddition) {
      ++_additionIntentEpoch;
      _additionTransferInFlight = false;
      _additionPresentationCovered = false;
      _additionCancelRequested = false;
    }
  }
}
