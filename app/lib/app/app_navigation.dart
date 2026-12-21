part of 'app_controller.dart';

extension _RouteActions on AppController {
  void _handleConnectionObservationChanged() {
    if (_disposed) return;
    if (_ignoredConnectionCauses.isNotEmpty &&
        !_ignoredConnectionCauses.containsAll(_connectionCauses)) {
      _ignoredConnectionCauses = const {};
    }
    _publishChange();
  }

  void _handleRecordHomeConnectionEvents() {
    final observation = connections?.observation;
    if (_disposed || observation == null) return;
    _securitySignals.observe(
      observation,
      session: _active && hasViewingContext
          ? WalletSelectionController.latest
          : null,
      eligible: stage == AppStage.shell && section == AppSection.home,
      hidden: hasPassphraseWallet,
    );
  }

  Set<ConnectionWarningCause> get _connectionCauses =>
      connections?.observation.homeBlockingCauses ?? const {};

  void _ignoreHomeConnectionWarning({required int walletEpoch}) {
    if (_disposed ||
        !_active ||
        stage != AppStage.shell ||
        !hasViewingContext ||
        walletEpoch != walletPresentationEpoch ||
        !homeConnectionBlocked) {
      return;
    }
    _ignoredConnectionCauses = _connectionCauses;
    _securitySignals.ignored(securityLogSession);
    _publishChange();
  }

  Future<void> _refreshAccountName() async {
    if (_disposed || !_active || stage != AppStage.shell || !hasLockedVault) {
      displayOwner.invalidate(notify: true);
      return;
    }
    if (accountNames.busy) return;
    await _loadPresentationForVerifiedVault();
  }

  void _selectSection(AppSection value) {
    if (busy) return;
    if (value == AppSection.home) _walletSettings.cancelNavigation();
    section = value;
    _publishChange();
  }

  Future<void> _goBack({bool resetSetup = false}) async {
    if (setupFlow.active) {
      if (setupFlow.saving) return;
      if (resetSetup) _setupResetToWelcome = true;
      await setupFlow.cancel();
      return;
    }
    _preparationSettingsVisit = null;
    if (_addition.cancelPending()) return;
    if (stage == AppStage.welcome && hasWalletAdditionRoute) {
      await closeWalletFull();
      return;
    }
    if (stage == AppStage.walletFull) {
      await closeWalletFull();
      return;
    }
    if (stage == AppStage.retirement) {
      await closeRetirement();
      return;
    }
    if (stage == AppStage.recoveryGuide) {
      await closeRecoveryGuide();
      return;
    }
    if (stage == AppStage.phraseView) {
      await closePhraseView();
      return;
    }
    if (stage == AppStage.addressCheck) {
      await closeAddressCheck();
      return;
    }
    if (stage == AppStage.unifiedScan) {
      await closeUnifiedScan();
      return;
    }
    if (stage == AppStage.requestReview) {
      if (requests.phase == RequestPhase.responded &&
          requests.response != null) {
        // Match iOS: system Back cannot silently retire a response QR.
        return;
      } else {
        await closeRequestReview();
      }
      return;
    }
    if (stage == AppStage.accountReveal) {
      await closeAccountReveal();
      return;
    }
    // A pending public probe cannot trap Prepare/How-to navigation. Native
    // recovery still owns a private lease and keeps the ordinary busy guard.
    if (busy && !canLeavePublicProbe) return;
    switch (stage) {
      case AppStage.loading:
      case AppStage.walletRemoved:
      case AppStage.walletFull:
      case AppStage.recoveryGuide:
      case AppStage.retirement:
      case AppStage.storageBlocked:
      case AppStage.welcome:
        return;
      case AppStage.checklist:
        if (_setupIntroductionPending || hasWalletAdditionRoute) {
          _setupIntroductionPending = false;
          _dispatch(AppEvent.backToWelcome);
        } else {
          _setupIntroductionPending = true;
        }
      case AppStage.protection:
        _dispatch(AppEvent.backToChecklist);
      case AppStage.offlineUpdate:
        closeOfflineUpdate();
        return;
      case AppStage.shell:
        if (!hasLockedVault) _dispatch(AppEvent.backToProtection);
      case AppStage.accountReveal:
      case AppStage.unifiedScan:
      case AppStage.requestReview:
      case AppStage.addressCheck:
      case AppStage.phraseView:
        return;
    }
    _publishChange();
  }
}
