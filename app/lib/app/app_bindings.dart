part of 'app_controller.dart';

extension _ControllerBindings on AppController {
  WalletSessionProjectionInputs _sessionInputs() =>
      WalletSessionProjectionInputs(
        active: _active,
        disposed: _disposed,
        networkVerified: _networkVerified,
        retirementPending: _retirement.pending,
        setupCleanupFault: _setupCleanupFault,
        setupProofPending: _expectedCreatedProfile != null,
        custodyFault: custodyFault,
        requestCleanupFault: requests.hasCleanupFault,
        addressCleanupFault: addresses.hasCleanupFault,
        unifiedCleanupFault: unified.hasCleanupFault,
        retirementDiagnostic: _retirement.diagnostic,
        phraseFailure: _phraseAttemptFailure,
      );

  WalletDisplayInputs _displayInputs() => WalletDisplayInputs(
    walletEpoch: walletPresentationEpoch,
    context: _walletIdentity,
    networkEpoch: signerNetworkState.epoch,
    active: _active,
    locked: hasLockedVault,
    shell: stage == AppStage.shell,
    disposed: _disposed,
    backgrounded: _inventoryReads.foregroundPending,
    settingsPaintBlocked:
        inventoryBusy ||
        networkBusy ||
        passphraseBusy ||
        recoveryBusy ||
        _retirement.pending ||
        custodyFault != null ||
        _setupCleanupFault ||
        _establishedInventoryFault,
  );

  void _bindListeners(
    AppAppearanceClient? appearanceService,
    SessionStateEventClient? sessionStates,
  ) {
    setupFlow.addListener(_forwardSetupFlowChange);
    addListener(_recordHomeConnectionEvents);
    connections?.addListener(_connectionObservationChanged);
    signer.addListener(_forwardSignerChange);
    final bootstrap = appearanceService == null
        ? PublicBootstrap(AppAppearanceController.requestTimeout)
        : null;
    unawaited(passwordKeyboard.load(bootstrap: bootstrap));
    autoLock.addListener(_forwardAutoLockChange);
    appearance.addListener(_forwardAppearanceChange);
    unawaited(appearance.load(bootstrap: bootstrap));
    pinShuffle.addListener(_forwardAppearanceChange);
    unawaited(pinShuffle.load(bootstrap: bootstrap));
    oneTimeAddressVerification.addListener(_forwardAccountNameChange);
    requests.addListener(_forwardSignerChange);
    addresses.addListener(_forwardSignerChange);
    _accountReveal.listenForRevocation();
    _sessionSubscription = (sessionStates ?? _vault).sessionStates.listen(
      onNativeSessionState,
    );
  }

  void _disposeOwners() {
    _disposed = true;
    passwordKeyboard.dispose();
    displayOwner.discardIdentity();
    _recoveryCloseTimer?.cancel();
    _inventoryReads.dispose();
    _phraseView.read?.presented();
    _accountRead?.presented();
    for (final presentation in _operationPresentations.values) {
      presentation.complete();
    }
    _operationPresentations.clear();
    _walletSettings.resetPresentation();
    setupFlow.removeListener(_forwardSetupFlowChange);
    setupFlow.dispose();
    _contextChange.dispose();
    extraWords.removeListener(_extraWordChanged);
    extraWords.dispose();
    unawaited(_sessionSubscription?.cancel());
    sessionProjection.dispose();
    ++_navigationEpoch;
    sessionProjection.invalidateObservation();
    displayOwner.invalidate();
    _accountReveal.invalidate();
    _phraseView.invalidate();
    _retirement.dispose();
    _phraseView.dispose();
    _accountReveal.dispose();
    _resume?.complete();
    _resume = null;
    removeListener(_recordHomeConnectionEvents);
    connections?.removeListener(_connectionObservationChanged);
    signer.removeListener(_forwardSignerChange);
    appearance.removeListener(_forwardAppearanceChange);
    appearance.dispose();
    pinShuffle.removeListener(_forwardAppearanceChange);
    pinShuffle.dispose();
    autoLock.removeListener(_forwardAutoLockChange);
    autoLock.dispose();
    oneTimeAddressVerification.removeListener(_forwardAccountNameChange);
    oneTimeAddressVerification.dispose();
    displayOwner.removeListener(_forwardDisplayChange);
    displayOwner.dispose();
    requests.removeListener(_forwardSignerChange);
    requests.dispose();
    addresses.removeListener(_forwardSignerChange);
    addresses.dispose();
    unified.removeListener(_forwardUnifiedChange);
    unified.dispose();
  }
}
