part of 'app_controller.dart';

/// Serializes wallet observations and keeps at most one follow-up request.
/// The session projection owns the published result and its validity epoch.
final class _WalletInventory {
  _WalletInventory(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;
  _InventoryRequest? _pending;
  _InventoryFlight? _flight;
  int? _emptyEntryInspectionEpoch;
  int? _authenticationEpoch;
  // Controls the initial UI attempt only. Native process state decides whether
  // viewing is ready; this flag grants no signing or key-access authority.
  bool _coldEntryAttempted = false;

  bool _foregroundPending = false;
  // A real foreground whose route could not refresh. Only that route's exit
  // drains it; a later transient resume never replays it.
  bool _foregroundDeferred = false;

  bool get authenticating => _authenticationEpoch != null;
  bool get hasPending => _pending != null;
  bool get inFlight => _flight != null;
  bool get preparingEntry => _flight?.presentationDeadline != null;
  bool get preparingSavedVault => preparingEntry && _flight!.savedVault;
  bool get foregroundPending => _foregroundPending;
  bool get foregroundDeferred => _foregroundDeferred;

  void queueInitialEntry() {
    _pending = (reason: _InventoryReason.initialEntry, authenticate: false);
  }

  // Flutter can resume before Android grants window focus. The exact native
  // privacy release can arrive on either side of the inactive inventory reply.
  void onAndroidPrivacyReleased() {
    final flight = _flight;
    if (flight != null &&
        flight.request.reason == _InventoryReason.initialEntry) {
      flight.coverReleased = true;
    } else if (_pending?.reason == _InventoryReason.awaitingFocus) {
      queueColdEntry();
      unawaited(drain());
    }
  }

  void queueColdEntry() {
    _pending = (reason: _InventoryReason.coldEntry, authenticate: false);
  }

  void queueProtectedReadReturn() {
    _pending ??= (
      reason: _InventoryReason.protectedReadReturn,
      authenticate: false,
    );
  }

  void clearPending() => _pending = null;
  void resetColdEntry() => _coldEntryAttempted = false;
  void expectEmptyInspection(int epoch) => _emptyEntryInspectionEpoch = epoch;
  void clearEmptyInspection() => _emptyEntryInspectionEpoch = null;
  void requestOnResume() => _foregroundPending = true;

  void retireObservation() {
    _pending = null;
    _authenticationEpoch = null;
    _app.sessionProjection.finishObservationBusy();
    _coldEntryAttempted = false;
  }

  void pause() {
    if (_pending?.reason == _InventoryReason.awaitingFocus) queueColdEntry();
    if (!authenticating) {
      final flight = _flight;
      if (flight != null) {
        // Retain only the public observation trigger. An admitted protected
        // read is never replayed after a lifecycle interruption.
        _pending ??= (reason: flight.retryReason, authenticate: false);
      }
      _app.sessionProjection.invalidateObservation();
      _app.sessionProjection.finishObservationBusy();
    }
  }

  void resume() {
    // This foreground owns the background observation, even when its route
    // cannot refresh. Do not replay it after a later native prompt resumes.
    final foregroundReadPending = _foregroundPending;
    _foregroundPending = false;
    if (!_app.networkBusy &&
        !_app.recoveryBusy &&
        !authenticating &&
        !_app.passphraseBusy &&
        !_app.accountBusy &&
        !_app._retirement.pending &&
        _app.stage != AppStage.requestReview &&
        _app.stage != AppStage.unifiedScan &&
        _app.stage != AppStage.addressCheck &&
        _app.stage != AppStage.accountReveal &&
        _app.stage != AppStage.recoveryGuide &&
        _app.stage != AppStage.retirement) {
      if (foregroundReadPending) {
        _foregroundDeferred = false;
        unawaited(_request(_InventoryReason.foreground));
      } else {
        unawaited(drain());
      }
    } else if (foregroundReadPending) {
      _foregroundDeferred = true;
    }
  }

  // Bind the credential result to this exact observation, even if a later
  // request starts before the native reply arrives.
  ({Future<void> ready, VoidCallback retain})? get entryPresentation {
    final entry = _flight;
    if (entry == null) return null;
    return (
      ready: entry.presentation.future,
      retain: () => _retainPresentation(entry),
    );
  }

  void _retainPresentation(_InventoryFlight entry) {
    if (identical(_flight, entry)) {
      // Input and native checking retain their existing native lifetime.
      // Bound only the cleared public paint after a successful result.
      entry.presentationDeadline ??= Timer(
        const Duration(seconds: 15),
        () => _expirePresentation(entry),
      );
    }
  }

  void _expirePresentation(_InventoryFlight entry) {
    if (_app._disposed || !identical(_flight, entry)) {
      entry.presented();
      return;
    }
    _app.sessionProjection.invalidateObservation();
    _app._addition.uncover();
    _flight = null;
    _pending = null;
    _authenticationEpoch = null;
    _app.sessionProjection.finishObservationBusy();
    _app.sessionProjection.requireAuthentication();
    _app.sessionProjection.recordEntryClosed();
    _app.sessionProjection.recordEntryInspectionFailure(
      const NativeFailure('vault_expired'),
    );
    _app._dispatch(AppEvent.storageFault);
    _app.sessionProjection.markObservationCompleted();
    _notify();
    entry.presented();
  }

  Future<void> refresh() => _request(
    _app.stage == AppStage.loading
        ? _InventoryReason.coldEntry
        : _InventoryReason.manualRetry,
  );

  Future<void> inspect() =>
      _request(_InventoryReason.manualRetry, authenticate: true);

  Future<void> afterProtectedRead() =>
      _request(_InventoryReason.protectedReadReturn);

  Future<void> _request(
    _InventoryReason reason, {
    bool authenticate = false,
  }) async {
    final pending = _pending;
    _pending = (
      reason: reason,
      authenticate: authenticate || (pending?.authenticate ?? false),
    );
    await drain();
  }

  bool get _canDrain =>
      !(_app._disposed ||
          !_app._active ||
          _app.inventoryBusy ||
          _flight != null ||
          authenticating ||
          !_app._privateOwner.isIdle ||
          _app._retirement.pending ||
          _app.stage == AppStage.retirement ||
          _app.stage == AppStage.walletRemoved ||
          _app.stage == AppStage.walletFull ||
          _app.stage == AppStage.requestReview ||
          _app.requests.hasOwner ||
          _app.requests.hasCleanupFault ||
          _app.stage == AppStage.addressCheck ||
          _app.stage == AppStage.recoveryGuide ||
          _app.addresses.hasOwner ||
          _app.addresses.hasCleanupFault) &&
      !(_app._selectionDraining ||
          _app._privacyUnavailable ||
          _app._sessionLockFailed);

  Future<void> drain({bool routeExit = false}) async {
    // A deferred foreground read starts only from a restored Home/Settings
    // surface; from another origin it would replace that origin.
    if (routeExit &&
        _foregroundDeferred &&
        _app.stage == AppStage.shell &&
        _canDrain) {
      _pending ??= (reason: _InventoryReason.foreground, authenticate: false);
    }
    if (_pending == null || !_canDrain) return;
    final request = _pending!;
    _pending = null;
    final flight = _InventoryFlight(request);
    _flight = flight;
    late final _InventoryReadOutcome outcome;
    try {
      outcome = await _read(authenticate: request.authenticate);
    } finally {
      final retained =
          identical(_flight, flight) && flight.presentationDeadline != null;
      if (identical(_flight, flight)) _flight = null;
      flight.presented();
      if (retained && !_app._disposed) _notify();
    }
    if (outcome == _InventoryReadOutcome.inactive &&
        request.reason == _InventoryReason.initialEntry &&
        _pending == null) {
      if (flight.coverReleased) {
        queueColdEntry();
        await drain();
      } else {
        _pending = (
          reason: _InventoryReason.awaitingFocus,
          authenticate: false,
        );
      }
    } else if (outcome == _InventoryReadOutcome.deferred ||
        outcome == _InventoryReadOutcome.inactive) {
      _pending ??= (reason: flight.retryReason, authenticate: false);
    } else if (_pending != null) {
      // Another real trigger arrived while this observation was in flight.
      await drain();
    }
  }

  bool _isStale(int epoch) =>
      _app._disposed ||
      !_app._active ||
      epoch != _app.sessionProjection.inventoryEpoch;

  Future<_InventoryReadOutcome> _read({required bool authenticate}) async {
    final route = _app._state.stamp;
    _app.displayOwner.discardSettingsName();
    final epoch = _app.sessionProjection.beginObservation();
    final routeOnLoad =
        _app.stage == AppStage.loading || _app.stage == AppStage.storageBlocked;
    var entryRequested = authenticate;
    if (entryRequested) {
      _app.sessionProjection.clearEntryInspectionDiagnostics();
      _coldEntryAttempted = true;
      _authenticationEpoch = epoch;
    }
    _notify();
    VaultInventory? observed;
    VaultInspectionCode? failureCode;
    NativeSupportDiagnostic? failureDiagnostic;
    NativeFailure? caughtFailure;
    var openedProof = false;
    VaultEntryOpened? openedEntry;
    Future<void> enter() async {
      entryRequested = true;
      _coldEntryAttempted = true;
      _authenticationEpoch = epoch;
      _app.sessionProjection.clearEntryInspectionFailure();
      _notify();
      switch (await _app._vault.inspect()) {
        case final VaultEntryOpened result:
          observed = result.inventory;
          openedProof = true;
          openedEntry = result;
        case VaultEntryObserved(:final inventory):
          observed = inventory;
        case VaultEntryCancelled():
          caughtFailure = const NativeFailure('vault_cancelled');
          failureCode = VaultInspectionCode.inspectionCancelled;
      }
    }

    try {
      if (!_app._networkVerified) {
        await _app._vault.verifyNetwork();
        _app._networkVerified = true;
      }
      if (authenticate) {
        await enter();
      } else {
        observed = await _app._vault.inventory();
        // A storage hint may finish after departure. It cannot admit a new
        // native keypad/protected read in the retired lifecycle generation.
        if (_isStale(epoch)) {
          return _InventoryReadOutcome.stale;
        }
        if (observed?.state == VaultState.empty &&
            _emptyEntryInspectionEpoch == _app._walletEntryEpoch) {
          // A completed Lock may retain its native cover after an interrupted
          // release. EMPTY still needs an exact native inspect/Welcome handoff.
          await enter();
        } else if (observed?.state == VaultState.locked &&
            _app.custodyFault == null &&
            (_app._walletEntryState != WalletEntryState.opened ||
                _app._expectedCreatedProfile != null) &&
            (_app._walletEntryState != WalletEntryState.adding ||
                _app._expectedCreatedProfile != null)) {
          if (!_coldEntryAttempted || _app._expectedCreatedProfile != null) {
            await enter();
          } else {
            caughtFailure = const NativeFailure('vault_cancelled');
            failureCode = VaultInspectionCode.inspectionCancelled;
          }
        }
      }
    } on NativeFailure catch (failure) {
      caughtFailure = failure;
      if (failure is! CustodyFault) {
        failureCode = VaultInspectionCode.fromFailure(failure.code);
      }
      failureDiagnostic = failure.diagnostic;
    } catch (_) {
      caughtFailure = const NativeFailure('vault_inventory_unavailable');
      failureCode = VaultInspectionCode.channelUnavailable;
    }
    final settledFailure = caughtFailure;
    final settledInventory = observed;
    if (entryRequested && !_app._disposed && !_app._active) {
      _app._resume ??= Completer<void>();
      await _app._resume!.future;
    }
    if (entryRequested && _authenticationEpoch == epoch) {
      _authenticationEpoch = null;
    }
    if (_isStale(epoch)) {
      if (entryRequested &&
          !_app._disposed &&
          _app._active &&
          !_app.inventoryBusy) {
        unawaited(refresh());
      }
      return _InventoryReadOutcome.stale;
    }
    _app.sessionProjection.finishObservationBusy();
    // A saved setup must not remain under its ground cover after a deferred
    // proof. Use the existing storage problem and deliberate retry below;
    // other deferred observations still wait for a real owner/lifecycle event.
    final setupProofPending =
        _app._expectedCreatedProfile != null &&
        const {AppStage.checklist, AppStage.protection}.contains(route.stage);
    // A completed PIN presentation refusal has an actionable entry result,
    // even if there is no new foreground event to trigger an observation. It
    // carries a diagnostic; an inactive inspection that never began does not,
    // and is deferred like a busy one.
    final inactivePasscodeRefusal =
        entryRequested &&
        settledFailure?.code == 'vault_inactive' &&
        failureDiagnostic?.phase == 'inventory' &&
        failureDiagnostic?.reason == 'inactive';
    if (settledFailure != null &&
        NativeFailureInfo(settledFailure).deferred &&
        !setupProofPending &&
        !inactivePasscodeRefusal) {
      if (entryRequested && route.stage == AppStage.loading) {
        _pending = (reason: _InventoryReason.coldEntry, authenticate: true);
      }
      // Observation or proven non-admission only; never replay a protected
      // action here. A real foreground/owner-settled event drains this request.
      _notify();
      if (!entryRequested && settledFailure.code == 'vault_inactive') {
        return _InventoryReadOutcome.inactive;
      }
      return _InventoryReadOutcome.deferred;
    }
    if (route != _app._state.stamp) {
      _notify();
      return _InventoryReadOutcome.stale;
    }
    if (_app._privacyUnavailable) {
      // A completed read cannot publish Welcome/Home while native still
      // reports unavailable. The initial unknown has now become a real fault.
      if (settledFailure case final CustodyFault fault) {
        _app._ownCustodyFault ??= fault;
      }
      _app._showSessionFault();
      _app.sessionProjection.markObservationCompleted();
      _notify();
      return _InventoryReadOutcome.completed;
    }
    if (entryRequested && settledFailure == null) {
      _emptyEntryInspectionEpoch = null;
    }
    if (openedProof && settledFailure == null) {
      _app.sessionProjection.recordOpenedEntry(openedEntry!);
      _app.passphraseMessage = null;
      _app.accountMessage = null;
    } else if (entryRequested) {
      _app.sessionProjection.retireEntry();
      _app.displayOwner.retire();
    }
    _app.sessionProjection.recordInventoryObservation(settledInventory);
    if (settledInventory?.state == VaultState.empty) {
      _app._clearUnifiedScanFailure();
    }
    if (settledFailure case final CustodyFault fault) {
      _app._ownCustodyFault ??= fault;
    }
    _app.sessionProjection.recordObservationDiagnostics(
      entryRequested: entryRequested,
      settledFailure: settledFailure,
      settledInventory: settledInventory,
      failureCode: failureCode,
      failureDiagnostic: failureDiagnostic,
    );
    if (_app._setupCleanupFault || _app.custodyFault != null) {
      _app._dispatch(AppEvent.storageFault);
    } else if (_app._expectedCreatedProfile != null) {
      if (openedProof &&
          settledInventory?.state == VaultState.locked &&
          settledInventory?.profile == _app._expectedCreatedProfile!.wireId) {
        _app._expectedCreatedProfile = null;
        // Keep the inert setup frame while the verified vault loads its name.
        // Only this read can reuse it. Later unlocks have their own presentation.
        _flight?.savedVault = true;
        ++_app._setupCompletionSerial;
        _app._homeIntroductionPending = _app._setupCompletedFirstWallet;
        _app.connectionIntroductionPending = true;
        _app.section = AppSection.home;
        _app._dispatch(AppEvent.inventoryReady);
        _app.recoveryMessage = null;
      } else {
        _app._dispatch(AppEvent.storageFault);
        _app.recoveryMessage = _app.requiresInventoryAuthentication
            ? null
            : AppMessage.setupUnverified;
      }
    } else if (_app._walletEntryState == WalletEntryState.adding &&
        settledFailure == null &&
        const {
          VaultState.empty,
          VaultState.locked,
        }.contains(settledInventory?.state)) {
      // Setup cancellation must not reopen a former wallet or start its PIN
      // prompt. The public storage hint only keeps this setup route usable.
    } else if (_app._establishedProfile != null &&
        (settledInventory?.state != VaultState.locked ||
            settledInventory?.profile != _app._establishedProfile)) {
      _app.sessionProjection.recordEstablishedMismatch();
      _app._dispatch(AppEvent.storageFault);
      _app.recoveryMessage = switch (settledInventory?.state) {
        VaultState.empty => AppMessage.establishedWalletMissing,
        VaultState.locked => AppMessage.establishedProfileChanged,
        _ => null,
      };
    } else if (settledInventory == null ||
        (settledInventory.state == VaultState.locked &&
            _app._walletEntryState != WalletEntryState.opened) ||
        !const {
          VaultState.empty,
          VaultState.locked,
        }.contains(settledInventory.state)) {
      _app._dispatch(AppEvent.storageFault);
    } else if (routeOnLoad) {
      _app._dispatch(
        settledInventory.state == VaultState.locked
            ? AppEvent.inventoryReady
            : AppEvent.inventoryEmpty,
      );
    } else if (settledInventory.state == VaultState.locked &&
        _app.stage != AppStage.requestReview &&
        _app.stage != AppStage.accountReveal) {
      _app._dispatch(AppEvent.inventoryReady);
    }
    if (!_app._setupCleanupFault &&
        _app.custodyFault == null &&
        _app._expectedCreatedProfile == null &&
        _app._walletEntryState == WalletEntryState.opened &&
        settledInventory?.state == VaultState.locked &&
        (_app._establishedProfile == null ||
            settledInventory?.profile == _app._establishedProfile)) {
      _app.sessionProjection.clearEntryInspectionFailure();
      _app.sessionProjection.recordEstablishedProfile(
        settledInventory!.profile,
      );
      if (_app._establishedInventoryFault) _app.recoveryMessage = null;
      _app.sessionProjection.clearEstablishedMismatch();
    }
    if (_isStale(epoch)) {
      return _InventoryReadOutcome.stale;
    }
    var presentationLoaded = true;
    if (_app.hasLockedVault && _app.stage == AppStage.shell) {
      presentationLoaded = await _app._loadPresentationForVerifiedVault();
    }
    if (_isStale(epoch)) {
      return _InventoryReadOutcome.stale;
    }
    if (_app.displayOwner.foregroundPresentationRefresh) {
      if (settledFailure == null &&
          settledInventory?.state == VaultState.locked &&
          _app.hasViewingContext &&
          presentationLoaded) {
        _app.displayOwner.completeHomePresentationRefresh();
      } else {
        _app.displayOwner.failHomePresentationRefresh();
      }
    }
    if (settledInventory?.setupInterrupted == true &&
        (_app.stage == AppStage.welcome ||
            _app.recoveryMessage == AppMessage.recoveryInterrupted)) {
      _app.recoveryMessage = AppMessage.recoveryInterrupted;
      _app._setupInterruptionReceipt = Object();
    }
    // Any successful authoritative read after the deferral has observed the
    // post-background state; no later route exit may repeat it.
    if (settledFailure == null) _foregroundDeferred = false;
    _app.sessionProjection.markObservationCompleted();
    _notify();
    return _InventoryReadOutcome.completed;
  }

  void releaseFlight() {
    final flight = _flight;
    _flight = null;
    flight?.presented();
  }

  void dispose() => _flight?.presented();
}

enum _InventoryReadOutcome { completed, deferred, inactive, stale }

enum _InventoryReason {
  initialEntry,
  awaitingFocus,
  coldEntry,
  protectedReadReturn,
  foreground,
  manualRetry,
}

typedef _InventoryRequest = ({_InventoryReason reason, bool authenticate});

final class _InventoryFlight {
  _InventoryFlight(this.request);
  final _InventoryRequest request;
  bool coverReleased = false;
  bool savedVault = false;

  // Only the original public observation may consume first focus, once.
  _InventoryReason get retryReason => switch (request.reason) {
    _InventoryReason.initialEntry ||
    _InventoryReason.awaitingFocus => _InventoryReason.coldEntry,
    final reason => reason,
  };

  final presentation = Completer<void>();
  Timer? presentationDeadline;

  void presented() {
    presentationDeadline?.cancel();
    presentationDeadline = null;
    if (!presentation.isCompleted) presentation.complete();
  }
}
