part of 'app_controller.dart';

/// Owns recovery-word presentation, its read receipt and cancellation.
final class _PhraseView {
  _PhraseView(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  bool get phraseBusy =>
      _app._privateOwner.isKind(PrivateOperationKind.phrase) &&
      _app._privateOwner.current!.phase != PrivateOperationPhase.opening;
  bool phraseAcknowledged = false;
  AppMessage? phraseMessage;
  NativeFailure? _phraseAttemptFailure;
  AppStage _phraseOrigin = AppStage.shell;
  bool get phraseFromStorage => _phraseOrigin == AppStage.storageBlocked;
  String? _phraseId;
  int _phraseEpoch = 0;
  bool get _phraseClosing =>
      _app._privateOwner.isKind(PrivateOperationKind.phrase) &&
      _app._privateOwner.current!.phase == PrivateOperationPhase.closing;
  _PrivateRead? _phraseRead;
  _PrivateRead? get read => _phraseRead;
  int get epoch => _phraseEpoch;
  Future<void>? _phraseCleanup;

  bool get canViewRecoveryWords =>
      !_app.hasPassphraseWallet &&
      !_app.homeConnectionBlocked &&
      _app._walletEntryState == WalletEntryState.opened &&
      _app._networkVerified &&
      !_app.busy &&
      !_app._setupCleanupFault &&
      _app.custodyFault == null &&
      _app.inventory?.recoveryEligible == true &&
      !_app._retirement.pending &&
      !_app.requests.hasCleanupFault &&
      !_app.addresses.hasOwner &&
      !_app.addresses.hasCleanupFault &&
      const {
        AppStage.shell,
        AppStage.storageBlocked,
        AppStage.phraseView,
      }.contains(_app.stage);

  void openPhraseView() {
    if (!canViewRecoveryWords || _app.stage == AppStage.phraseView) return;
    if (_app.requests.hasOwner) {
      unawaited(_app._retireSigningOwnerThen(openPhraseView));
      return;
    }
    _phraseOrigin = _app.stage;
    _app._newPrivateRoute();
    _phraseRead = null;
    phraseAcknowledged = false;
    phraseMessage = null;
    _phraseAttemptFailure = null;
    _app._dispatch(AppEvent.openPhrase);
    _notify();
  }

  void acknowledgePhrase(bool value) {
    if (_app.busy || _app.stage != AppStage.phraseView) return;
    phraseAcknowledged = value;
    _notify();
  }

  /// Releases cleared credential paint after the route adopts its word owner.
  /// The opaque id has no read or native presentation authority.
  void phraseWordsPublished(String id) {
    final read = _phraseRead;
    if (!_app._disposed &&
        _app._active &&
        _app.stage == AppStage.phraseView &&
        read?.id == id &&
        _phraseId == id &&
        _app._operationIsCurrent(read!.lease)) {
      read.presented();
    }
  }

  Future<void> launchPhraseView({
    Future<PhraseOutcome> Function(
      String,
      Future<void> Function(),
      bool Function(),
    )?
    viewAuthorized,
  }) async {
    if (!canViewRecoveryWords ||
        !phraseAcknowledged ||
        _app.stage != AppStage.phraseView) {
      return;
    }
    final lease = _app._beginOperation(PrivateOperationKind.phrase);
    if (lease == null) return;
    final epoch = ++_phraseEpoch;
    final id = newPrivateOperationId();
    _phraseAttemptFailure = null;
    final read = _PrivateRead(id, lease);
    _phraseRead = read;
    _phraseId = id;
    var closedNormally = false;

    phraseAcknowledged = false;
    phraseMessage = null;
    _app._consumeSetupCompletedMessage();
    _notify();
    try {
      if (_app._disposed || !_app._active || epoch != _phraseEpoch) return;
      read.readReturn = ProtectedReadReturn.pending;
      final result = await NativeOutcome.capture(
        () => _app._phrase.launch(id),
        operation: NativeOperation.phrase,
      );
      read.readReturn = result.protectedReadReturn;
      var outcome = result.valueOrThrow;
      if (outcome == PhraseOutcome.readAuthorized) {
        if (viewAuthorized == null) {
          throw const NativeFailure('phrase_unavailable');
        }
        if (_app._disposed ||
            !_app._active ||
            epoch != _phraseEpoch ||
            !_app._operationIsCurrent(lease)) {
          return;
        }
        final wordSelection = WalletSelectionController.latest;
        // Ownership survives a covered wait. The word surface separately
        // requires active foreground before borrowing or publishing words.
        outcome = await viewAuthorized(
          id,
          () => _app._phrase.cancel(id),
          () =>
              WalletSelectionController.latest == wordSelection &&
              !_app._disposed &&
              epoch == _phraseEpoch &&
              _app._operationIsCurrent(lease) &&
              _app.stage == AppStage.phraseView,
        );
      }
      if (_app._disposed ||
          epoch != _phraseEpoch ||
          !_app._operationIsCurrent(lease)) {
        return;
      }
      _phraseAttemptFailure = null;
      closedNormally = true;
    } on NativeFailure catch (failure) {
      if (_app._disposed || epoch != _phraseEpoch) {
        if (failure is CustodyFault) {
          await _app._latePrivateFault(read, failure, phrase: true);
        }
        return;
      }
      if (failure is WordDisplayTerminationFailure &&
          failure.cleanupUncertain) {
        _app._setupCleanupFault = true;
      }
      if (NativeFailureInfo(failure).deferred) {
        phraseMessage = null;
        return;
      }
      _phraseAttemptFailure = failure;
      if (failure is CustodyFault) _app._ownCustodyFault ??= failure;
      if (failure.code == 'vault_storage') _app._setupCleanupFault = true;
      if (!NativeFailureInfo(failure).terminalFor(NativeOperation.phrase) &&
          !_phrasePresentationFailureCodes.contains(failure.code) &&
          failure.code != 'phrase_not_supported') {
        var uncertain = false;
        try {
          await _app._phrase.cancel(id);
        } catch (_) {
          uncertain = true;
        }
        if (_app._disposed || epoch != _phraseEpoch) return;
        if (uncertain) _app._setupCleanupFault = true;
      }
      final policyChange = BiometricPolicyChange.fromCode(failure.code);
      if (policyChange != null) _app._walletSettings.advanceSecurityRevision();
      phraseMessage = failure.code == 'vault_recovery_screenshot_exposure'
          ? AppMessage.phraseScreenshotExposure
          : _app._setupCleanupFault
          ? AppMessage.custodyCleanupUncertain
          : policyChange != null
          ? biometricPolicyChangeAppMessage(policyChange)
          : switch (NativeFailureInfo(failure).kind) {
              // Deliberate native Cancel returns PhraseOutcome.cancelled.
              // An error with this code still retains its failure diagnostic.
              NativeFailureKind.cancelled => AppMessage.phraseIncompleteActive,
              NativeFailureKind.denied => AppMessage.phraseIncompleteActive,
              NativeFailureKind.expired => AppMessage.phraseExpired,
              _ => switch (failure.code) {
                'vault_phrase_interrupted' => AppMessage.phraseInterrupted,
                'vault_screen_capture_active' =>
                  AppMessage.recoveryScreenCaptureActive,
                'vault_screenshot_taken' => AppMessage.phraseScreenshotTaken,
                'vault_recovery_screenshot_exposure' =>
                  AppMessage.phraseScreenshotExposure,
                'phrase_not_supported' => AppMessage.phraseUnavailable,
                _ => AppMessage.phraseIncompleteActive,
              },
            };
      if (!_app._setupCleanupFault &&
          failure.code == 'vault_recovery_screenshot_exposure') {
        _app.recoveryMessage = AppMessage.phraseScreenshotExposure;
      }
    } catch (_) {
      var uncertain = false;
      try {
        await _app._phrase.cancel(id);
      } catch (_) {
        uncertain = true;
      }
      if (_app._disposed || epoch != _phraseEpoch) return;
      _phraseAttemptFailure = const NativeFailure('phrase_unavailable');
      if (uncertain) _app._setupCleanupFault = true;
      phraseMessage = AppMessage.phraseIncompleteStorage;
    } finally {
      if (!_app._disposed && epoch == _phraseEpoch) {
        _phraseId = null;
        while (!_app._disposed && epoch == _phraseEpoch && !_app._active) {
          _app._resume ??= Completer<void>();
          await _app._resume!.future;
        }
        if (!_app._disposed && epoch == _phraseEpoch) {
          _app._settleOperation(lease, PrivateCloseOutcome.released);
          _app._blockAfterCleanup();
          if (!closedNormally &&
              read.readReturn == ProtectedReadReturn.returned) {
            await _observePhraseRead(read);
          }
          if (closedNormally &&
              !_app._disposed &&
              _app._active &&
              epoch == _phraseEpoch &&
              _app.stage == AppStage.phraseView) {
            await closePhraseView();
          }

          _notify();
        }
      } else if (!_app._disposed &&
          identical(_phraseRead, read) &&
          read.cleanup != null &&
          read.cleanupEpoch == _phraseEpoch &&
          read.cleanupRoute == _app._privateRouteEpoch) {
        // Background can close the route before its original read replies.
        // Observe that exact drained read without reopening its presentation.
        await read.cleanup;
        if (!_app._disposed &&
            identical(_phraseRead, read) &&
            read.cleanupEpoch == _phraseEpoch &&
            read.cleanupRoute == _app._privateRouteEpoch) {
          await _observePhraseRead(read);
        }
      }
      read.presented();
    }
  }

  Future<void> _observePhraseRead(_PrivateRead read) async {
    if (!read.readReturn.requiresObservation ||
        read.inventoryObservationRequested) {
      return;
    }
    read.inventoryObservationRequested = true;
    await _app._inventoryReads.afterProtectedRead();
  }

  Future<void> closePhraseView() {
    if (_phraseClosing) return _phraseCleanup ?? Future<void>.value();
    if (_app._disposed || _app.stage != AppStage.phraseView) {
      return Future<void>.value();
    }
    final lease = _app._privateOwner.isKind(PrivateOperationKind.phrase)
        ? _app._privateOwner.current
        : null;
    if (lease != null) _app._privateOwner.close(lease);
    final route = _app._state.stamp;
    final done = Completer<void>();
    _phraseCleanup = done.future;
    final epoch = ++_phraseEpoch;

    phraseAcknowledged = false;
    final id = _phraseId;
    // A terminal native reply clears _phraseId before this route closes. Keep
    // its exact completed read so the restored Settings surface gets a fresh
    // presentation read after lifecycle concealment invalidated its caches.
    final read = id == null || _phraseRead?.id == id ? _phraseRead : null;
    _phraseRead = read;
    if (read != null) {
      read.cleanup = done.future;
      read.cleanupEpoch = epoch;
      read.cleanupRoute = _app._privateRouteEpoch;
    }
    _notify();
    unawaited(() async {
      try {
        if (id != null) await _app._phrase.cancel(id);
      } catch (_) {
        _app._setupCleanupFault = true;
      }
      if (!_app._disposed && epoch == _phraseEpoch) {
        _phraseId = null;
        _phraseAttemptFailure = null;
        _app._settleOperation(lease, PrivateCloseOutcome.released);
        // A passive read on the storage-problem origin must not become a
        // startup retry that routes to Home. Observe while still on the phrase
        // route, then restore that origin through its existing route fence.
        if (_phraseOrigin == AppStage.storageBlocked && read != null) {
          await _observePhraseRead(read);
          if (_app._disposed || epoch != _phraseEpoch) {
            done.complete();
            return;
          }
        }
        _app._dispatch(
          _phraseOrigin == AppStage.storageBlocked
              ? AppEvent.storageFault
              : AppEvent.closePhrase,
          from: route,
        );
        _app._blockAfterCleanup();
        if (_app._setupCleanupFault) {
          _app.recoveryMessage = AppMessage.custodyCleanupUncertain;
        }
        _notify();
      }
      if (!_app._disposed && epoch == _phraseEpoch && read != null) {
        await _observePhraseRead(read);
      }
      if (!_app._disposed &&
          epoch == _phraseEpoch &&
          _app._inventoryReads.foregroundDeferred) {
        await _app._inventoryReads.drain(routeExit: true);
      }
      read?.presented();
      done.complete();
    }());
    return done.future;
  }

  void invalidate() {
    ++_phraseEpoch;
  }

  void dispose() {
    final phraseId = _phraseId;
    _phraseId = null;
    if (phraseId != null) {
      unawaited(_app._phrase.cancel(phraseId).catchError((_) {}));
    }
  }
}
