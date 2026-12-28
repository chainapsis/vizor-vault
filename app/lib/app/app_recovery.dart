part of 'app_controller.dart';

extension _RecoveryActions on AppController {
  Future<void> _runRecovery(RecoveryMode mode) async {
    if (!canAttemptRecovery) return;
    _setupResetToWelcome = false;
    try {
      await _launchRecovery(mode);
    } finally {
      _recoveryCloseTimer?.cancel();
      _recoveryCloseTimer = null;
      _recoveryClosing = false;
      _recoveryCloseDelayed = false;
      _setupResetToWelcome = false;
      if (!_disposed) _publishChange();
    }
  }

  Future<void> _launchRecovery(RecoveryMode mode) async {
    final profile = selectedProfile!;
    final lease = _beginOperation(PrivateOperationKind.recovery);
    if (lease == null) return;
    _newPrivateRoute();
    final firstWalletSetup = !hasWalletAdditionRoute;
    final attemptEpoch = _navigationEpoch;
    displayOwner.invalidate();

    recoveryMessage = null;
    _publishChange();
    RecoveryOutcome? outcome;
    NativeFailure? presentationFailure;
    try {
      if (_disposed || !_active) return;
      outcome = await setupFlow.run(
        mode,
        profile,
        firstSetup: firstWalletSetup && !pinShuffle.setupComplete,
      );
      final closedWithoutSaving =
          outcome == RecoveryOutcome.cancelled ||
          outcome == RecoveryOutcome.cancelledAfterBackupExhaustion;
      // A full-screen native presenter can hide the Flutter host while owning
      // its foreground checks. Preserve its exact, drained no-save result;
      // an operation retired by actual background cannot publish setup completion.
      if (_disposed ||
          !_privateOwner.owns(lease) ||
          (!closedWithoutSaving && !_operationIsCurrent(lease))) {
        outcome = null;
        return;
      }
      if (outcome == RecoveryOutcome.completed) {
        _expectedCreatedProfile = profile;
        _setupCompletedFirstWallet = firstWalletSetup;
        if (firstWalletSetup) unawaited(pinShuffle.markSetupComplete());
      } else if (outcome == RecoveryOutcome.capacityReached) {
        recoveryMessage = null;
        _dispatch(AppEvent.walletCapacityReached);
      } else if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) {
        recoveryMessage = null;
      } else {
        recoveryMessage = null;
      }
    } on NativeFailure catch (failure) {
      if (_recoveryPresentationFailureCodes.contains(failure.code)) {
        presentationFailure = failure;
      }
      if (failure.code == 'vault_storage' || setupFlow.cleanupUncertain) {
        _setupCleanupFault = true;
      }
      if (!_disposed) {
        recoveryMessage = switch (failure.code) {
          'vault_expired' => AppMessage.setupExpired,
          'vault_denied' => AppMessage.setupIncomplete,
          'vault_inactive' => AppMessage.setupInterrupted,
          'vault_recovery_interrupted' => AppMessage.recoveryInterrupted,
          'vault_screen_capture_active' =>
            AppMessage.recoveryScreenCaptureActive,
          'vault_screenshot_taken' => AppMessage.recoveryScreenshotTaken,
          'vault_recovery_screenshot_exposure' =>
            mode == RecoveryMode.restore
                ? AppMessage.recoveryScreenshotExposure
                : AppMessage.recoveryScreenshotDiscarded,
          'vault_storage' => AppMessage.setupCleanupUncertain,
          _ => AppMessage.setupIncomplete,
        };
      }
    } catch (_) {
      if (!_disposed) {
        recoveryMessage = AppMessage.setupIncomplete;
      }
    } finally {
      while (!_disposed && !_active) {
        _resume ??= Completer<void>();
        await _resume!.future;
      }
      final completedInventoryBeforeReturn = _completedInventorySerial;
      final cancelledAdditionWelcome =
          !_disposed &&
          _active &&
          attemptEpoch == _navigationEpoch &&
          _walletEntryState == WalletEntryState.adding &&
          outcome == RecoveryOutcome.cancelled &&
          presentationFailure == null &&
          !setupFlow.cleanupUncertain &&
          !_setupCleanupFault &&
          custodyFault == null;
      if (!_disposed &&
          _walletEntryState == WalletEntryState.adding &&
          outcome != RecoveryOutcome.completed &&
          !cancelledAdditionWelcome) {
        sessionProjection.recordEntryClosed();
        // A failed restore must revoke addition even if its native failure
        // arrives without a preceding session-fault event. Keep this operation
        // until Lock confirms retirement; inventory cannot race its cleanup.
        try {
          await _vault.lockWallet();
          if (_session?.selection != SessionSelection.locked ||
              _privacyUnavailable ||
              _sessionLockFailed) {
            _setupCleanupFault = true;
          }
        } catch (_) {
          _setupCleanupFault = true;
        }
        if (stage != AppStage.walletFull) _dispatch(AppEvent.walletEntryClosed);
      }
      _settleOperation(
        lease,
        setupFlow.cleanupUncertain || _setupCleanupFault
            ? PrivateCloseOutcome.failed
            : PrivateCloseOutcome.released,
      );
      if (cancelledAdditionWelcome) {
        // Native drained this attempt and issued a fresh keyless ticket.
        // Dart retains only navigation, never that ticket or an old claim.
        _addition.returnToWelcome();
        sessionProjection.requireAuthentication();
        _inventoryReads.clearPending();
        recoveryMessage = null;
        _dispatch(
          stage == AppStage.protection
              ? AppEvent.setupCancelled
              : AppEvent.walletSetup,
        );
        _publishChange();
      }
      if (!_disposed && !cancelledAdditionWelcome) {
        if (setupFlow.cleanupUncertain ||
            _setupCleanupFault ||
            _privacyUnavailable) {
          // An unconfirmed owner may still hold native storage. Keep custody
          // blocked without queuing another read behind that same owner.
          _inventoryReads.clearPending();
          _dispatch(AppEvent.storageFault);
        } else {
          await _inventoryReads.afterProtectedRead();
        }
        if (!_active && !setupFlow.cleanupUncertain) {
          final waiting = _beginOperation(PrivateOperationKind.recovery);
          _resume ??= Completer<void>();
          await _resume!.future;
          _settleOperation(waiting, PrivateCloseOutcome.released);
          if (!_disposed) {
            await _inventoryReads.afterProtectedRead();
          }
        }
      }
      if (!_disposed && !cancelledAdditionWelcome) {
        final sameAttempt = attemptEpoch == _navigationEpoch;
        if (mode == RecoveryMode.create &&
            outcome == RecoveryOutcome.cancelled &&
            _setupResetToWelcome &&
            sameAttempt &&
            !setupFlow.cleanupUncertain &&
            !_setupCleanupFault &&
            custodyFault == null &&
            _inventoryFailure == null &&
            _canSetUpObservedStore) {
          selectedProfile = null;
          recoveryMessage = null;
          _dispatch(AppEvent.setupCancelled);
        } else if (((mode == RecoveryMode.restore &&
                    (outcome == RecoveryOutcome.cancelled ||
                        presentationFailure != null)) ||
                outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) &&
            sameAttempt) {
          if (!_setupCleanupFault &&
              custodyFault == null &&
              _inventoryFailure == null &&
              _canSetUpObservedStore) {
            if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion ||
                presentationFailure != null ||
                _setupResetToWelcome) {
              selectedProfile = null;
              if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) {
                recoveryMessage = null;
              }
              _dispatch(AppEvent.setupCancelled);
            }
            // A cancelled Import keeps its readiness result. Cleanup must still
            // prove that setup is permitted before that screen is safe.
          } else {
            _dispatch(AppEvent.storageFault);
          }
        } else if (sameAttempt &&
            mode == RecoveryMode.create &&
            presentationFailure?.code == 'vault_recovery_interrupted' &&
            _completedInventorySerial > completedInventoryBeforeReturn &&
            !_setupCleanupFault &&
            custodyFault == null &&
            _inventoryFailure == null &&
            inventory?.state == VaultState.empty) {
          selectedProfile = null;
          _dispatch(AppEvent.setupCancelled);
        }

        _publishChange();
      }
      setupFlow.resultPresented();
    }
  }
}
