part of 'app_controller.dart';

/// Owns one selected-wallet removal at a time, including any unresolved receipt.
/// The app still owns navigation, the shared operation lease and inventory.
final class _WalletRetirement {
  _WalletRetirement(this._app, this._client, this._notify);

  final AppController _app;
  final RetirementClient _client;
  final VoidCallback _notify;

  _RetirementAttempt? _attempt;
  AppStage _origin = AppStage.shell;
  RetirementDiagnostic? _diagnostic;
  AppMessage? message;

  bool get pending => _attempt != null;
  bool get fromRecoveryGuide => _origin == AppStage.recoveryGuide;
  RetirementDiagnostic? get diagnostic => _diagnostic;
  bool get busy =>
      _app._privateOwner.isKind(PrivateOperationKind.retirement) &&
      _app._privateOwner.current!.phase != PrivateOperationPhase.opening;

  void selectionRetired() => _attempt?.selectionRetired = true;
  void backgrounded() => _attempt?.backgrounded = true;

  bool get _cleanupSafe =>
      !_app._setupCleanupFault &&
      !_app.requests.hasCleanupFault &&
      !_app.addresses.hasCleanupFault;
  bool get _hasRetirableStorage =>
      _app._establishedProfile != null ||
      _app._expectedCreatedProfile != null ||
      _app.custodyFault != null ||
      (_app.inventory != null && _app.inventory!.state != VaultState.empty);
  bool get _canStart =>
      _app._walletEntryState == WalletEntryState.opened &&
      !_app.hasPassphraseWallet &&
      !_app._disposed &&
      _app._active &&
      !_app.busy &&
      !_app._privateWork &&
      _cleanupSafe &&
      _hasRetirableStorage;

  bool get canOpen =>
      _canStart &&
      const {
        AppStage.shell,
        AppStage.storageBlocked,
        AppStage.recoveryGuide,
      }.contains(_app.stage);
  bool get canLaunch => _canStart && _app.stage == AppStage.retirement;
  bool get canCheck =>
      !_app._disposed &&
      _app._active &&
      !busy &&
      _app.stage == AppStage.retirement &&
      _attempt != null &&
      _cleanupSafe;

  void open() {
    if (!canOpen) return;
    if (_app.requests.hasOwner) {
      unawaited(_app._retireSigningOwnerThen(open));
      return;
    }
    if (_app.stage == AppStage.recoveryGuide &&
        _app._guideOrigin == AppStage.retirement) {
      unawaited(_app.closeRecoveryGuide());
      return;
    }
    _origin = _app.stage;
    ++_app._navigationEpoch;
    _app.sessionProjection.invalidateObservation();
    _app.displayOwner.invalidate(
      preserveHomePresentation: true,
      preserveAvatarPresentation: true,
    );
    // Public intent and cancellation must preserve eligible late custody faults.
    // Their generations change only after verified removal and a fresh empty read.
    message = null;
    _app._dispatch(AppEvent.openRetirement);
    _notify();
  }

  Future<void> launch() {
    if (_attempt case final attempt?) {
      return attempt.task ?? Future<void>.value();
    }
    if (!canLaunch) return Future<void>.value();
    final lease = _app._beginOperation(PrivateOperationKind.retirement);
    if (lease == null) return Future<void>.value();
    final attempt = _RetirementAttempt(newPrivateOperationId());
    _diagnostic = null;
    _attempt = attempt;
    final task = _awaitReceipt(attempt);
    unawaited(() async {
      try {
        _record(attempt, await _client.launch(attempt.id));
      } catch (error) {
        // Credential expiry or cancellation can precede native removal.
        // Still reconcile the exact receipt. Unavailability alone cannot
        // establish that removal never began.
        attempt.launchRefused =
            error is CustodyFault ||
            (error is NativeFailure &&
                (NativeFailureInfo(error).deferred ||
                    error.code == 'vault_expired' ||
                    error.code == 'vault_cancelled' ||
                    error.code == 'retirement_refused'));
        _retainFailure(attempt, error);
        await _query(attempt);
      }
    }());
    return task;
  }

  void _retainFailure(_RetirementAttempt attempt, Object error) {
    if (!_app._disposed &&
        identical(_attempt, attempt) &&
        error is CustodyFault) {
      _app._ownCustodyFault ??= error;
      attempt.custodyFault ??= error;
      return;
    }
    if (!_app._disposed &&
        identical(_attempt, attempt) &&
        error is NativeFailure &&
        error.code == 'vault_cancelled' &&
        error.retirementDiagnostic != null) {
      _diagnostic ??= error.retirementDiagnostic;
      if (attempt.receipt != null &&
          attempt.receipt != RetirementStatus.cancelled) {
        _app._setupCleanupFault = true;
      } else {
        // The native exact receipt is still cancellation, never removal proof.
        // Keep its fixed support reason without converting it to a storage fault.
        _record(attempt, RetirementStatus.cancelled);
      }
      return;
    }
    if (!_app._disposed &&
        identical(_attempt, attempt) &&
        error is NativeFailure &&
        error.code == 'vault_storage') {
      _diagnostic ??= error.retirementDiagnostic;
      _app._setupCleanupFault = true;
    }
  }

  void _record(_RetirementAttempt attempt, RetirementStatus status) {
    if (_app._disposed) return;
    if (attempt.receipt != null && attempt.receipt != status) {
      _app._setupCleanupFault = true;
      _app._showSessionFault();
      _notify();
      throw const NativeFailure('vault_storage');
    }
    if (!identical(_attempt, attempt)) return;
    if (status == RetirementStatus.absent && !attempt.launchRefused) {
      throw const NativeFailure('retirement_unconfirmed');
    }
    attempt.receipt = status;
    attempt.pending?.complete(status);
    attempt.pending = null;
  }

  Future<void> _query(_RetirementAttempt attempt) {
    if (_app._disposed || !identical(_attempt, attempt)) {
      return Future<void>.value();
    }
    if (attempt.receipt != null) return Future<void>.value();
    if (attempt.cancellation case final pending?) return pending;
    final done = Completer<void>();
    attempt.cancellation = done.future;
    unawaited(() async {
      try {
        _record(attempt, await _client.cancel(attempt.id));
      } catch (error) {
        _retainFailure(attempt, error);
        attempt.pending?.completeError(
          const NativeFailure('retirement_unconfirmed'),
        );
        attempt.pending = null;
      } finally {
        attempt.cancellation = null;
        done.complete();
      }
    }());
    return done.future;
  }

  void reconcile({bool resumed = false}) {
    final attempt = _attempt;
    if (_app._disposed ||
        !_app._active ||
        attempt == null ||
        (!attempt.selectionRetired && !attempt.backgrounded) ||
        attempt.cancellation != null ||
        (!resumed && attempt.task != null)) {
      return;
    }
    // An unconfirmed launch can release its Dart lease while the native exact
    // receipt remains outstanding. Reattach its consumer before querying;
    // recording a later receipt alone cannot restart the completed task.
    if (resumed) attempt.backgrounded = false;
    if (attempt.task == null) unawaited(_awaitReceipt(attempt));
    if (attempt.receipt == null) unawaited(_query(attempt));
  }

  Future<void> _awaitReceipt(_RetirementAttempt attempt) {
    if (_app._privateOwner.isKind(PrivateOperationKind.retirement)) {
      _app._privateOwner.enterNative(_app._privateOwner.current!);
    } else {
      _app._beginOperation(PrivateOperationKind.retirement);
    }
    message = null;
    attempt.pending = attempt.receipt == null
        ? Completer<RetirementStatus>()
        : null;
    final reply = attempt.receipt == null
        ? attempt.pending!.future
        : Future.value(attempt.receipt!);
    final task = _finish(attempt, reply);
    attempt.task = task;
    _notify();
    return task;
  }

  Future<void> _finish(
    _RetirementAttempt attempt,
    Future<RetirementStatus> reply,
  ) async {
    try {
      final status = await reply;
      if (_app._disposed || !identical(_attempt, attempt)) return;
      if (status == RetirementStatus.cancelled ||
          (status == RetirementStatus.absent && attempt.launchRefused)) {
        _attempt = null;
        if (attempt.custodyFault != null) {
          _app._retireWalletPresentation();
          message = null;
          _app._dispatch(AppEvent.storageFault);
        } else {
          if (attempt.selectionRetired) {
            // Keep the public cancellation result until Keep. Native context stays
            // retired, and only leaving this result may begin a fresh entry.
            _app._retireWalletPresentation();
            _app._inventoryReads.queueColdEntry();
          }
          message = AppMessage.removalCancelled;
        }
      } else {
        await _acceptRemovedReceipt(attempt);
      }
    } catch (error) {
      _retainFailure(attempt, error);
      if (!_app._disposed && identical(_attempt, attempt)) {
        message = _cleanupSafe
            ? AppMessage.removalUnconfirmed
            : AppMessage.removalCleanupUncertain;
      }
    } finally {
      attempt.task = null;
      if (!_app._disposed &&
          (_attempt == null || identical(_attempt, attempt))) {
        _app._settleOperation(
          _app._privateOwner.isKind(PrivateOperationKind.retirement)
              ? _app._privateOwner.current
              : null,
          PrivateCloseOutcome.released,
        );
        _notify();
        if (_app.stage == AppStage.loading) await _app._inventoryReads.drain();
      }
    }
  }

  Future<void> _acceptRemovedReceipt(_RetirementAttempt attempt) async {
    // Only native knows whether deletion reset the network. Cold entry verifies
    // before inventory. The close-only path has no inventory read of its own.
    _app._networkVerified = false;
    var verified = false;
    while (true) {
      while (!_app._disposed && !_app._active && identical(_attempt, attempt)) {
        _app._resume ??= Completer<void>();
        await _app._resume!.future;
      }
      if (_app._disposed || !identical(_attempt, attempt)) return;
      if (!_cleanupSafe ||
          !_app.requests.canAcceptVerifiedRetirement ||
          !_app.addresses.canAcceptVerifiedRetirement) {
        throw const NativeFailure('vault_storage');
      }
      if (attempt.selectionRetired || verified) break;
      await _app._vault.verifyNetwork();
      verified = true;
    }
    _app._networkVerified = verified && !attempt.selectionRetired;
    // The exact native receipt proves deletion of the selected slot. Other
    // slots are not queried or exposed by the completion surface.
    _app.requests.acceptVerifiedVaultRetirement();
    _app.addresses.acceptVerifiedVaultRetirement();
    _app._retireWalletPresentation();
    _app._ownCustodyFault = null;
    _attempt = null;
    _diagnostic = null;
    _app.sessionProjection.clearInventory();
    _app.selectedProfile = null;
    _app.guideProblem = null;
    if (attempt.selectionRetired) {
      _app._dispatch(AppEvent.walletEntryClosed);
      _app._inventoryReads.queueColdEntry();
    } else {
      _app._dispatch(AppEvent.retirementVerified);
    }
  }

  Future<void> checkAgain() {
    final attempt = _attempt;
    if (attempt == null || !canCheck) return Future<void>.value();
    final task = _awaitReceipt(attempt);
    if (attempt.receipt == null) unawaited(_query(attempt));
    return task;
  }

  Future<void> close() async {
    if (_app._disposed || !_app._active || _app.stage != AppStage.retirement) {
      return;
    }
    if (_attempt case final attempt?) {
      final task = attempt.task ?? _awaitReceipt(attempt);
      await _query(attempt);
      await task;
      if (_app._disposed ||
          _attempt != null ||
          _app.stage != AppStage.retirement) {
        return;
      }
    }
    _app._dispatch(switch (_origin) {
      AppStage.storageBlocked => AppEvent.closeBlockedRetirement,
      AppStage.recoveryGuide => AppEvent.closeGuideRetirement,
      _ => AppEvent.closeRetirement,
    });
    _app._blockAfterCleanup();
    _notify();
    if (_app.stage == AppStage.shell &&
        (_app._inventoryReads.hasPending ||
            _app._inventoryReads.foregroundDeferred)) {
      await _app._inventoryReads.drain(routeExit: true);
    } else if (_app.stage == AppStage.shell && _app.hasLockedVault) {
      await _app._loadPresentationForVerifiedVault();
    }
  }

  void dispose() {
    if (_attempt case final attempt?) {
      unawaited(
        _client.cancel(attempt.id).then<void>((_) {}, onError: (Object _) {}),
      );
    }
  }
}

class _RetirementAttempt {
  _RetirementAttempt(this.id);
  final String id;
  RetirementStatus? receipt;
  CustodyFault? custodyFault;
  bool launchRefused = false;
  bool selectionRetired = false;
  bool backgrounded = false;
  Completer<RetirementStatus>? pending;
  Future<void>? task, cancellation;
}
