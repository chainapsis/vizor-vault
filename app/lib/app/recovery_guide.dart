part of 'app_controller.dart';

/// Tracks the origin and return path for recovery guidance.
final class _RecoveryGuide {
  _RecoveryGuide(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  AppStage _guideOrigin = AppStage.storageBlocked;
  RecoveryTopic recoveryTopic = RecoveryTopic.deviceFault;
  VaultProblem? guideProblem;

  bool get canOpenRecoveryGuide =>
      !_app._disposed &&
      _app._active &&
      !_app.inventoryBusy &&
      !_app._privateWork &&
      (_app.stage == AppStage.storageBlocked ||
          _app.stage == AppStage.shell ||
          ((_app.stage == AppStage.welcome ||
                  _app.stage == AppStage.protection) &&
              _app.recoveryMessage == AppMessage.recoveryScreenshotExposure) ||
          (_app.stage == AppStage.retirement && _app.canLaunchRetirement) ||
          _app.stage == AppStage.recoveryGuide);
  bool get guideFromStorage => _guideOrigin == AppStage.storageBlocked;

  Future<void> reviewRecoveryWordExposure() async {
    if (_app.recoveryMessage != AppMessage.recoveryScreenshotExposure &&
        _app.recoveryMessage != AppMessage.phraseScreenshotExposure &&
        _app.phraseMessage != AppMessage.phraseScreenshotExposure) {
      return;
    }
    if (_app.stage == AppStage.phraseView) {
      final navigation = _app._navigationEpoch;
      await _app.closePhraseView();
      if (_app._disposed || navigation != _app._navigationEpoch) return;
    }
    openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
  }

  void openRecoveryGuide({RecoveryTopic topic = RecoveryTopic.deviceFault}) {
    if (!canOpenRecoveryGuide) return;
    if ((_app.stage == AppStage.welcome || _app.stage == AppStage.protection) &&
        topic != RecoveryTopic.phraseExposure) {
      return;
    }
    if (_app.requests.hasOwner) {
      unawaited(
        _app._retireSigningOwnerThen(() => openRecoveryGuide(topic: topic)),
      );
      return;
    }
    if (_app.stage == AppStage.retirement &&
        _app._retirement.fromRecoveryGuide) {
      recoveryTopic = topic;
      unawaited(_app.closeRetirement());
      return;
    }
    if (_app.stage != AppStage.recoveryGuide) {
      _guideOrigin = _app.stage;
      guideProblem = _app.stage == AppStage.storageBlocked
          ? _app.storageProblem
          : null;
    }
    ++_app._navigationEpoch;
    _app.sessionProjection.invalidateObservation();
    recoveryTopic = topic;
    _app._dispatch(AppEvent.openRecoveryGuide);
    _notify();
  }

  Future<void> closeRecoveryGuide() async {
    if (_app._disposed ||
        _app.stage != AppStage.recoveryGuide ||
        !_app._active) {
      return;
    }
    ++_app._navigationEpoch;
    guideProblem = null;
    if (_guideOrigin == AppStage.storageBlocked ||
        (_guideOrigin == AppStage.retirement &&
            (_app.custodyFault != null ||
                _app._setupCleanupFault ||
                _app.requests.hasCleanupFault ||
                _app.addresses.hasCleanupFault))) {
      _app._dispatch(AppEvent.storageFault);
      _notify();
    } else {
      _app._dispatch(switch (_guideOrigin) {
        AppStage.welcome => AppEvent.backToWelcome,
        AppStage.protection => AppEvent.backToProtection,
        AppStage.retirement => AppEvent.closeRemovalGuide,
        _ => AppEvent.closeRecoveryGuide,
      });
      _app._blockAfterCleanup();
      _notify();
    }
    if (_app.stage == AppStage.shell && _app.hasLockedVault) {
      if (_app._inventoryReads.hasPending ||
          _app._inventoryReads.foregroundDeferred) {
        await _app._inventoryReads.drain(routeExit: true);
      } else {
        await _app._loadPresentationForVerifiedVault();
      }
    }
  }
}
