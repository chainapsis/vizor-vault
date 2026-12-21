part of 'app_controller.dart';

/// Retains public preparation paint, never a wallet or native setup grant.
final class _PreparationSettingsVisit {
  _PreparationSettingsVisit(this.route);
  final AppRouteStamp route;
  bool returned = false;
  bool selectionRetired = false;
}

extension _SetupActions on AppController {
  void _reconcileSetupConfirmations(Iterable<DeviceCheckId> required) {
    if (stage != AppStage.checklist && stage != AppStage.protection) return;
    final previous = _setupConfirmations.length;
    _setupConfirmations.retainAll(required);
    if (_setupConfirmations.length != previous) _publishChange();
  }

  void _toggleSetupConfirmation(DeviceCheckId id) {
    if ((stage != AppStage.checklist && stage != AppStage.protection) ||
        _setupIntroductionPending ||
        busy) {
      return;
    }
    if (!_setupConfirmations.add(id)) _setupConfirmations.remove(id);
    _publishChange();
  }

  bool get _preservesPreparationSettings =>
      _preparationSettingsVisit?.route == _state.stamp &&
      const {AppStage.checklist, AppStage.protection}.contains(stage) &&
      !_setupIntroductionPending &&
      inventory?.state == VaultState.empty &&
      _privateOwner.isIdle &&
      !hasWalletAdditionRoute &&
      !_setupCleanupFault;

  void _finishPreparationSettingsVisit() {
    final visit = _preparationSettingsVisit;
    if (visit != null &&
        visit.returned &&
        visit.selectionRetired &&
        !_selectionDraining) {
      _preparationSettingsVisit = null;
    }
  }

  Future<void> _openPreparationSettings(Future<bool> Function() open) async {
    if (_disposed ||
        !_active ||
        busy ||
        !const {AppStage.checklist, AppStage.protection}.contains(stage)) {
      return;
    }
    final visit =
        !busy &&
            inventory?.state == VaultState.empty &&
            _privateOwner.isIdle &&
            !hasWalletAdditionRoute &&
            !_setupIntroductionPending
        ? _PreparationSettingsVisit(_state.stamp)
        : null;
    _preparationSettingsVisit = visit;
    var opened = false;
    try {
      opened = await open();
    } finally {
      if (!opened && identical(_preparationSettingsVisit, visit)) {
        _preparationSettingsVisit = null;
      }
    }
  }

  void _handleForwardSetupFlowChange() {
    if (!_disposed &&
        recoveryBusy &&
        setupFlow.cancelling &&
        _recoveryCloseTimer == null) {
      _recoveryClosing =
          _setupResetToWelcome ||
          const {
            SetupFlowPhase.wordsReady,
            SetupFlowPhase.quizReady,
            SetupFlowPhase.backupConfirmed,
          }.contains(setupFlow.cancellationSource);
      _recoveryCloseTimer = Timer(const Duration(seconds: 3), () {
        if (_disposed) return;
        _recoveryClosing = true;
        _recoveryCloseDelayed = true;
        _publishChange();
      });
    }
    if (!_disposed) _publishChange();
  }

  Future<void> _continueSetupLock() async {
    final frame = setupFlow.publicFrame;
    if (!setupLockInteractive || frame == null) return;
    final choice = setupFlow.shuffleChoice;
    if (offersPinShuffle &&
        setupFlow.method == SetupCredentialMethod.pin &&
        choice != null &&
        (choice != pinShuffle.enabled || pinShuffle.error != null)) {
      if (!await pinShuffle.set(choice) ||
          _disposed ||
          !setupLockInteractive ||
          !identical(setupFlow.publicFrame, frame)) {
        return;
      }
    }
    await setupFlow.continueFlow();
  }

  void _handlePassphraseAccountChanged() {
    if (passphraseAccounts.cleanupUncertain) {
      _setupCleanupFault = true;
      _blockAfterCleanup();
    }
    _publishChange();
  }

  Future<void> _acknowledgeSetupInterruption() async {
    if (_disposed ||
        !_active ||
        setupInterruptionReceipt == null ||
        _setupInterruptionAckInFlight) {
      return;
    }
    final navigation = _navigationEpoch;
    _setupInterruptionAckInFlight = true;
    try {
      await _vault.acknowledgeSetupInterruption();
      if (!_disposed && navigation == _navigationEpoch) {
        _setupInterruptionReceipt = null;
      }
    } on NativeFailure {
      // A later inventory observation may offer the unconsumed result again.
    } finally {
      _setupInterruptionAckInFlight = false;
    }
  }

  bool get _canEnterRestore =>
      !_disposed &&
      _active &&
      _networkVerified &&
      !busy &&
      !_setupCleanupFault &&
      _expectedCreatedProfile == null &&
      custodyFault == null &&
      _canSetUpObservedStore &&
      !requests.hasOwner &&
      !requests.hasCleanupFault &&
      !addresses.hasOwner &&
      !addresses.hasCleanupFault;

  bool get _canSetUpObservedStore =>
      (_addition.welcome && _walletEntryState == WalletEntryState.opened) ||
      (_walletEntryState == WalletEntryState.closed &&
          inventory?.state == VaultState.empty) ||
      (_walletEntryState == WalletEntryState.adding &&
          const {
            VaultState.empty,
            VaultState.locked,
          }.contains(inventory?.state));

  RecoveryProfile? get _preferredSetupProfile {
    if (_walletEntryState == WalletEntryState.adding &&
        inventory?.state == VaultState.locked) {
      for (final profile in recoveryProfiles) {
        if (profile.wireId == inventory?.profile) return profile;
      }
      return null;
    }
    return signer.capability?.preferredRecoveryProfile;
  }

  Future<void> _inspectProtection() async {
    if (busy || stage == AppStage.storageBlocked) return;
    if (!_dispatch(AppEvent.inspectProtection)) return;
    selectedProfile = _preferredSetupProfile;
    _publishChange();
    await runCapabilityProbe();
  }

  Future<void> _runCapabilityProbe() async {
    if (busy) return;
    await signer.probe();
    if (_disposed) return;
    selectedProfile = _preferredSetupProfile;
    _publishChange();
  }
}
