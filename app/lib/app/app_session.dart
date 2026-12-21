part of 'app_controller.dart';

extension _SessionEvents on AppController {
  void _showSessionFault() {
    _inventoryReads.clearPending();
    _dispatch(AppEvent.storageFault);
    recoveryMessage = AppMessage.custodyCleanupUncertain;
  }

  void _onNativeSessionState(SessionState state) {
    final change = sessionProjection.adoptSession(state);
    if (change == null) return;
    final previous = change.previous;
    final command = _privateOwner.current?.kind;
    if (state.selection == SessionSelection.locking ||
        (state.selection == SessionSelection.locked &&
            !_active &&
            command == PrivateOperationKind.retirement)) {
      _retirement.selectionRetired();
    }
    // An inventory probe can temporarily mask this same context before its
    // reply. Preserve that read's route/diagnostic owner, while native context
    // admission remains unavailable. A real selection/hidden change still retires it.
    final inventoryContextObservation =
        _inventoryReads.inFlight &&
        previous != null &&
        previous.selection == state.selection &&
        previous.hidden == state.hidden &&
        !state.storageFault &&
        !state.lockFailed &&
        previous.context.available != state.context.available;
    final ownsTransition =
        inventoryContextObservation ||
        const {
          PrivateOperationKind.passphrase,
          PrivateOperationKind.network,
          PrivateOperationKind.walletLock,
          PrivateOperationKind.retirement,
        }.contains(command);
    if (previous != null && previous.context != state.context) {
      displayOwner.discardIdentity();
      displayOwner.discardSettingsName();
      // Its cached Security log rows belong to the previous context.
      _walletSettings.discardPresentation();
      accountAvatars.invalidate(preservePresentation: ownsTransition);
      if (!ownsTransition) {
        displayOwner.clearReturnTarget();
        displayOwner.invalidate();
        displayOwner.clearHomePresentation();
        final owner = _privateOwner.current;
        if (owner != null &&
            const {
              PrivateOperationKind.account,
              PrivateOperationKind.phrase,
              PrivateOperationKind.request,
              PrivateOperationKind.address,
              PrivateOperationKind.unifiedScan,
            }.contains(owner.kind)) {
          _sessionRetiredOwners.add(owner);
        }
        if (stage == AppStage.accountReveal) unawaited(closeAccountReveal());
        if (stage == AppStage.phraseView) unawaited(closePhraseView());
        if (stage == AppStage.requestReview) {
          unawaited(closeRequestReview());
        } else {
          unawaited(requests.close(terminal: true));
        }
        if (stage == AppStage.addressCheck) {
          unawaited(closeAddressCheck());
        } else {
          unawaited(addresses.close());
        }
        if (stage == AppStage.unifiedScan) {
          unawaited(closeUnifiedScan());
        } else {
          unawaited(unified.close());
        }
        // Establishing the first context belongs to its in-flight entry read;
        // it must not queue a second inventory read over Settings readback.
        if (previous.context.available) _inventoryReads.requestOnResume();
      }
    }
    if (state.storageFault || state.lockFailed) {
      _showSessionFault();
    } else if (state.addition &&
        state.selection != SessionSelection.locking &&
        (_addition.transferring ||
            _walletEntryState == WalletEntryState.adding)) {
      if (_walletEntryState != WalletEntryState.adding) {
        _retireWalletPresentation(forAddition: true);
        sessionProjection.recordAddition();
      }
    } else if ((state.selection == SessionSelection.locked ||
            state.selection == SessionSelection.locking) &&
        previous != null &&
        (previous.selection != state.selection ||
            previous.addition != state.addition) &&
        (command != PrivateOperationKind.walletLock ||
            (_addition.transferring &&
                state.selection == SessionSelection.locking)) &&
        !_retirement.pending) {
      if (_preservesPreparationSettings) {
        _preparationSettingsVisit!.selectionRetired = true;
        _finishPreparationSettingsVisit();
      } else if (command == PrivateOperationKind.recovery &&
          stage == AppStage.walletFull) {
        // Cleanup revokes the addition before its public refusal can close.
        // Keep that result until Done; it alone may start fresh credential entry.
        _retireWalletPresentation();
      } else {
        final owner = _privateOwner.current;
        if (owner != null) _sessionRetiredOwners.add(owner);
        if (command == PrivateOperationKind.passphrase) {
          _contextChange.retire();
        }
        if (setupFlow.active) unawaited(setupFlow.cancel());
        // Native can publish Lock before the failed credential reply. Keep
        // only the read being closed eligible to report its custody fault.
        final closingRead = switch (command) {
          PrivateOperationKind.phrase => _phraseView.read,
          PrivateOperationKind.account => _accountRead,
          _ => null,
        };
        final retiringRoute = _privateRouteEpoch;
        _retireWalletPresentation();
        if (closingRead != null &&
            identical(closingRead.lease, owner) &&
            closingRead.cleanupRoute == retiringRoute) {
          closingRead.cleanupRoute = _privateRouteEpoch;
        }
        if (custodyFault != null) {
          _dispatch(AppEvent.storageFault);
        } else {
          _dispatch(AppEvent.walletEntryClosed);
          _inventoryReads.queueColdEntry();
        }
      }
    }
    _retirement.reconcile();
    _discardClosedSessionRequestNotice();
    _publishChange();
    if (_active &&
        _inventoryReads.hasPending &&
        !_selectionDraining &&
        !privacyLockFailure) {
      scheduleMicrotask(() {
        if (!_disposed && _active) unawaited(_inventoryReads.drain());
      });
    }
  }

  Future<SessionState> _settledSession() async {
    final current = _session;
    if (current != null &&
        (!_selectionDraining || current.lockFailed || current.storageFault)) {
      return current;
    }
    // Bound only this observation; Rust still owns the Lock and its outcome.
    return sessionProjection.sessionChanges
        .where(
          (state) =>
              state.selection != SessionSelection.locking ||
              state.lockFailed ||
              state.storageFault,
        )
        .timeout(
          const Duration(seconds: 120),
          onTimeout: (sink) =>
              sink.addError(const NativeFailure('wallet_lock_unconfirmed')),
        )
        .first;
  }

  void _discardClosedSessionRequestNotice() {
    final state = _session;
    if (state != null &&
        state.selection == SessionSelection.locked &&
        !state.storageFault &&
        !state.lockFailed &&
        requests.hasUnconfirmedResponse &&
        requests.canAcceptVerifiedRetirement) {
      // The exact request drained and native confirmed full selection retirement.
      // A subsequently opened wallet must not inherit the former wallet's notice.
      requests.acceptVerifiedWalletLock();
    }
  }

  void _setActive(bool active) {
    if (_disposed) return;
    _active = active;
    if (!active) {
      _accountReveal.cancelScanHandoff();
      _addition.invalidateCapacity();
      _inventoryReads.pause();
      // A native full-screen intent also hides the Flutter host view. Native
      // scene/Activity callbacks own cancellation before irreversible commit.
      if (stage == AppStage.accountReveal && !accountBusy) {
        unawaited(closeAccountReveal());
      }
      if (stage == AppStage.phraseView && !phraseBusy) {
        phraseAcknowledged = false;
      }
    } else {
      _resume?.complete();
      _resume = null;
      _discardClosedSessionRequestNotice();
      _inventoryReads.resume();
    }
    _publishChange();
  }

  /// Drops display caches and publication epochs, without editing stored metadata
  /// or abandoning native owners that still have to drain.
  void _retireWalletPresentation({bool forAddition = false}) {
    _entry.clearLockPresentation();
    _contextChange.clearClosing();
    _walletSettings.resetPresentation();
    _preparationSettingsVisit = null;
    sessionProjection.discardSummary();
    displayOwner.discardIdentity();
    _addition.retire(forAddition: forAddition);
    sessionProjection.recordEntryClosed();
    _inventoryReads.clearEmptyInspection();
    sessionProjection.retireEntry();
    sessionProjection.invalidateObservation();
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    _inventoryReads.retireObservation();
    sessionProjection.clearEstablishedObservation();
    _expectedCreatedProfile = null;
    sessionProjection.clearEstablishedMismatch();
    displayOwner.retire();
    connectionIntroductionPending = false;
    accountAcknowledged = false;
    phraseAcknowledged = false;
    accountMessage = null;
    phraseMessage = null;
    passphraseMessage = null;
    networkSwitchFailed = false;
    retirementMessage = null;
    walletSecurityMessage = null;
    recoveryMessage = null;
    _clearUnifiedScanFailure();
    section = AppSection.home;
  }

  bool get _cameraPermissionOwnsPresentation =>
      PlatformPrivacyEventClient.instance.hasCameraPermissionTicket &&
      _privateOwner.current != null &&
      _privateOwner.current!.phase != PrivateOperationPhase.closing &&
      (unified.phase == UnifiedScanPhase.permission ||
          requests.phase == RequestPhase.permission ||
          addresses.phase == AddressPhase.permission);

  // Vault entry uses Flutter input. Its pending native result cannot turn a
  // real hidden/paused transition into a temporary native-modal cover.
  bool get _nativeModalOwnsPresentation =>
      // Native wallet-selection retirement remains authoritative for actual
      // background/lock. A full-screen native controller can hide or pause its
      // Flutter host without surrendering the operation it is presenting.
      _cameraPermissionOwnsPresentation ||
      (recoveryBusy && setupFlow.nativeCovered) ||
      const {
        PrivateOperationKind.phrase,
        PrivateOperationKind.passphrase,
        PrivateOperationKind.retirement,
        PrivateOperationKind.passcodeChange,
        PrivateOperationKind.vaultBiometrics,
        PrivateOperationKind.vaultSigningSettings,
      }.contains(_privateOwner.current?.kind);

  /// Conceals transient Flutter feedback while an existing native presenter owns
  /// the screen. This is presentation state only, not admission or custody.

  void _onLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        (state != AppLifecycleState.resumed &&
            _preparationSettingsVisit?.returned == true)) {
      _preparationSettingsVisit = null;
    }
    final cameraPermissionCover = _cameraPermissionOwnsPresentation;
    final hiddenWallet = hasPassphraseWallet;
    autoLock.onLifecycle(state);
    unified.onLifecycle(state, preservePermissionPrompt: cameraPermissionCover);
    requests.onLifecycle(
      state,
      preservePermissionPrompt: cameraPermissionCover,
    );
    addresses.onLifecycle(
      state,
      preservePermissionPrompt: cameraPermissionCover,
    );
    final secretRoute =
        stage == AppStage.phraseView || stage == AppStage.accountReveal;
    final actualBackground =
        const {
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        }.contains(state) &&
        (state == AppLifecycleState.detached ||
            ((!_nativeModalOwnsPresentation || secretRoute) &&
                !cameraPermissionCover &&
                !_preservesPreparationSettings));
    if (actualBackground) {
      _retirement.backgrounded();
      if (stage == AppStage.phraseView) unawaited(closePhraseView());
      if (stage == AppStage.accountReveal) unawaited(closeAccountReveal());
    }
    if (actualBackground) {
      // Host visibility is presentation only. It cannot close a hidden context
      // or predict whether an OS prompt is actual background.
      displayOwner.retainHomePresentationForForegroundRefresh();
      displayOwner.invalidate(
        preserveHomePresentation: true,
        preserveAvatarPresentation: true,
      );
      displayOwner.discardIdentity();
      _inventoryReads.requestOnResume();
    }
    setActive(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed && _preservesPreparationSettings) {
      _preparationSettingsVisit!.returned = true;
      _finishPreparationSettingsVisit();
    }
    if (state == AppLifecycleState.resumed) {
      _retirement.reconcile(resumed: true);
    }
    if (const {
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        }.contains(state) &&
        stage == AppStage.requestReview &&
        !cameraPermissionCover &&
        (state == AppLifecycleState.detached ||
            hiddenWallet ||
            autoLock.delay == AutoLockDelay.immediately ||
            !requests.canRetainDisplay)) {
      unawaited(closeRequestReview());
    }
  }
}
