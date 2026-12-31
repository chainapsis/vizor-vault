part of 'app_controller.dart';

/// Owns passphrase-account transitions and verified presentation refresh for the selected context.
final class _WalletContextChange {
  _WalletContextChange(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  bool _closingPassphrasePresentation = false;
  bool get closingPassphrasePresentation =>
      _closingPassphrasePresentation &&
      _app._active &&
      _app.stage == AppStage.shell;
  bool get passphraseBusy =>
      _app._privateOwner.isKind(PrivateOperationKind.passphrase) ||
      closingPassphrasePresentation;
  AppMessage? passphraseMessage;
  String? _passphraseId;
  int _passphraseEpoch = 0;

  Future<bool> loadPresentationForVerifiedVault() async {
    final result = await _app.displayOwner.refreshVerified();
    final context = result.unavailableHidden;
    if (context == null) return result.ready;
    if (!_app._disposed && _app._active && context == _app._walletIdentity) {
      final lease = _app._beginOperation(PrivateOperationKind.passphrase);
      if (lease != null) {
        try {
          await _closeUnnamedHiddenContext(context);
        } catch (_) {
          // Failed native cleanup blocks custody below; a busy refusal leaves
          // the context open for a retry. Never paint it in either case.
        } finally {
          _app._settleOperation(lease, PrivateCloseOutcome.released);
          _app._blockAfterCleanup();
        }
      }
    }
    if (!_app._disposed &&
        _app._active &&
        _app.hasLockedVault &&
        _app._walletContext == WalletContextKind.base) {
      return loadPresentationForVerifiedVault();
    }
    return false;
  }

  Future<void> refreshContextAfterRefusal() async {
    // The result's preceding snapshot has already revoked the old echo.
    _app.displayOwner.clearHomePresentation();
    if (!_app._disposed) _notify();
  }

  Future<void> openPassphraseWallet() => _changePassphraseWallet(close: false);

  Future<void> closePassphraseWallet() => _changePassphraseWallet(close: true);

  void _expirePassphrasePresentation(int epoch, PrivateOperationLease lease) {
    if (_app._disposed || epoch != _passphraseEpoch) return;
    // Native closure already completed. Retire only its unadopted public
    // successor; a late status/name/inventory read cannot publish over Retry.
    ++_passphraseEpoch;
    _passphraseId = null;
    _app._inventoryReads.releaseFlight();
    _app._retireWalletPresentation();
    _app._settleOperation(lease, PrivateCloseOutcome.released);
    _app.sessionProjection.requireAuthentication();
    _app.sessionProjection.recordEntryInspectionFailure(
      const NativeFailure('vault_expired'),
    );
    _app._dispatch(AppEvent.storageFault);
    _app.sessionProjection.markObservationCompleted();
    _app.passphraseAccounts.release();
    _notify();
  }

  Future<void> _changePassphraseWallet({required bool close}) async {
    if (!_app.canManagePassphraseWallet ||
        close != _app.hasPassphraseWallet ||
        (!close && _app.homeConnectionBlocked)) {
      return;
    }
    // Own the change before the first wait. Retiring a signing owner can
    // outlast a brief focus loss, which must not drop a confirmed Return.
    final lease = _app._beginOperation(PrivateOperationKind.passphrase);
    if (lease == null) return;
    if (close) {
      _app.displayOwner.retainHomePresentationForForegroundRefresh();
      _closingPassphrasePresentation = true;
    }
    final epoch = ++_passphraseEpoch;
    final id = newPrivateOperationId();
    var readReturn = ProtectedReadReturn.notAttempted;
    Timer? presentationDeadline;
    try {
      if (_app.requests.hasOwner) {
        _notify();
        // An explicit context change terminally retires accepted round
        // prefixes too.
        await _app.requests.close(terminal: true);
        // Native admits a close only in the foreground. A confirmed Return
        // waits there. An unstarted opening is dropped as before.
        while (close &&
            !_app._disposed &&
            epoch == _passphraseEpoch &&
            !_app._active) {
          _app._resume ??= Completer<void>();
          await _app._resume!.future;
        }
        // The lease already keeps other work out. Repeat only what this
        // cleanup or a native transition can change.
        if (_app._disposed ||
            epoch != _passphraseEpoch ||
            !_app._active ||
            !_app._operationIsCurrent(lease) ||
            _app.requests.hasCleanupFault ||
            _app.custodyFault != null ||
            !_app.hasLockedVault ||
            _app.stage != AppStage.shell ||
            _app._walletContext == WalletContextKind.unavailable ||
            close != _app.hasPassphraseWallet ||
            (!close && _app.homeConnectionBlocked)) {
          return;
        }
      }
      if (!close) {
        _app.displayOwner.rememberReturnTarget();
      }
      _app.displayOwner.invalidateLookup();
      _passphraseId = id;

      _app.displayOwner.discardSettingsName();
      // The native result may return to this same base selection. Retain only
      // its confirmed paint; `allowed` hides it while the context is
      // unavailable or hidden, and selection retirement still clears it
      // unconditionally.
      _app.accountAvatars.invalidate(preservePresentation: true);
      passphraseMessage = null;
      _app.networkSwitchFailed = false;
      _app._newPrivateRoute();
      _notify();
      if (_app._disposed || epoch != _passphraseEpoch || !_app._active) return;
      var opened = false;
      if (close) {
        await _app._passphrase.close(id);
        if (!_app._disposed && epoch == _passphraseEpoch) {
          presentationDeadline = Timer(
            const Duration(seconds: 15),
            () => _expirePassphrasePresentation(epoch, lease),
          );
        }
      } else {
        final result = await NativeOutcome.capture(
          () => _app._passphrase.launch(id),
          operation: NativeOperation.passphrase,
        );
        readReturn = result.protectedReadReturn;
        opened = result.valueOrThrow == PassphraseOutcome.opened;
        if (!_app._disposed && epoch == _passphraseEpoch) {
          presentationDeadline = Timer(
            const Duration(seconds: 15),
            () => _expirePassphrasePresentation(epoch, lease),
          );
        }
      }
      if (_app._disposed ||
          epoch != _passphraseEpoch ||
          !_app._operationIsCurrent(lease)) {
        return;
      }
      final identity = _app._walletIdentity;
      final selected = identity.kind;
      if (_app._disposed || epoch != _passphraseEpoch) return;
      if (selected == WalletContextKind.unavailable ||
          (!close && opened && selected != WalletContextKind.passphrase) ||
          (!close && !opened && selected != WalletContextKind.base) ||
          (close && selected != WalletContextKind.base)) {
        throw const NativeFailure('invalid_passphrase_result');
      }
      if (selected == WalletContextKind.passphrase &&
          _app.walletDisplayIdentity == null &&
          !await _app.displayOwner.refreshProjection()) {
        if (_app._disposed ||
            !_app._active ||
            epoch != _passphraseEpoch ||
            identity != _app._walletIdentity ||
            !_app._operationIsCurrent(lease)) {
          return;
        }
        await _closeUnnamedHiddenContext(identity);
        throw const NativeFailure('vault_unavailable');
      }
      if (selected != WalletContextKind.passphrase) {
        _app.displayOwner.clearReturnTarget();
      }
    } on NativeFailure catch (failure) {
      if (_app._disposed || epoch != _passphraseEpoch) return;
      if (failure is CustodyFault) _app._ownCustodyFault ??= failure;
      if (failure.code == 'vault_storage') _app._setupCleanupFault = true;
      if (!NativeFailureInfo(failure).terminalFor(NativeOperation.passphrase) &&
          failure.code != 'passphrase_not_supported') {
        _app._setupCleanupFault = true;
        if (close) {
          // A repeated global close could target a replacement context.
          _app._setupCleanupFault = true;
        } else {
          try {
            await _app._passphrase.cancel(id);
          } catch (_) {
            _app._setupCleanupFault = true;
          }
        }
      }
      if (_app._disposed ||
          epoch != _passphraseEpoch ||
          !_app._operationIsCurrent(lease)) {
        return;
      }
      passphraseMessage = switch (failure.code) {
        'vault_cancelled' || 'vault_denied' =>
          failure.diagnostic == null ? null : AppMessage.walletChangeBusy,
        'vault_expired' => AppMessage.passphraseExpired,
        'vault_inactive' || 'vault_busy' => AppMessage.walletChangeBusy,
        'passphrase_not_supported' ||
        'vault_unavailable' => AppMessage.passphraseUnavailable,
        _ => AppMessage.walletChangeFailed,
      };
    } catch (_) {
      if (_app._disposed || epoch != _passphraseEpoch) return;
      _app._setupCleanupFault = true;
      if (!close) {
        try {
          await _app._passphrase.cancel(id);
        } catch (_) {
          _app._setupCleanupFault = true;
        }
      } else {
        _app._setupCleanupFault = true;
      }
      if (_app._disposed ||
          epoch != _passphraseEpoch ||
          !_app._operationIsCurrent(lease)) {
        return;
      }
      passphraseMessage = AppMessage.walletChangeFailed;
    } finally {
      if (!_app._disposed && epoch == _passphraseEpoch) {
        _passphraseId = null;
        while (!_app._disposed && epoch == _passphraseEpoch && !_app._active) {
          _app._resume ??= Completer<void>();
          await _app._resume!.future;
        }
        if (!_app._disposed && epoch == _passphraseEpoch) {
          _app._settleOperation(lease, PrivateCloseOutcome.released);
          _app._blockAfterCleanup();
          if (_app.stage == AppStage.shell &&
              (readReturn.requiresObservation || close)) {
            // Known terminal close failures still reconcile the selected
            // context. Bound that public paint too, without timing native close.
            if (close || _app.passphraseAccounts.presented) {
              presentationDeadline ??= Timer(
                const Duration(seconds: 15),
                () => _expirePassphrasePresentation(epoch, lease),
              );
            }
            await _app._inventoryReads.afterProtectedRead();
          }
          _closingPassphrasePresentation = false;
          _app.passphraseAccounts.release();
          if (!_app._disposed) _notify();
        }
      }
      presentationDeadline?.cancel();
      // A native selection transition may retire this command's paint before
      // its exact terminal reply arrives. That reply still releases its lease.
      if (!_app._disposed && epoch != _passphraseEpoch) {
        _app._settleOperation(lease, PrivateCloseOutcome.released);
      }
    }
  }

  Future<void> _closeUnnamedHiddenContext(WalletContextIdentity context) async {
    if (_app._disposed || !_app._active || context != _app._walletIdentity) {
      return;
    }
    try {
      await _app._passphrase.close(newPrivateOperationId());
      if (!_app._disposed && _app._active && _app.hasPassphraseWallet) {
        throw const NativeFailure('vault_storage');
      }
      _app.displayOwner.clearReturnTarget();
      passphraseMessage = AppMessage.passphraseUnavailable;
    } on NativeFailure catch (failure) {
      if (NativeFailureInfo(failure).kind == NativeFailureKind.busy) {
        // Nothing was closed. The unnamed context stays unpainted and can be
        // closed again by the next presentation read or from Settings.
        passphraseMessage = AppMessage.walletChangeBusy;
      } else {
        _app._setupCleanupFault = true;
      }
      rethrow;
    } catch (_) {
      _app._setupCleanupFault = true;
      rethrow;
    }
  }

  Future<void> refreshWalletSummary() async {
    final stamp = _app.sessionProjection.captureSummaryStamp(
      WalletSelectionController.latest,
    );
    final context = stamp.context;
    if (context.kind == WalletContextKind.unavailable) return;
    // Optional ID/avatar retries must not delay the independent vault count.
    if (_app._disposed || !_app._active || context != _app._walletIdentity) {
      return;
    }
    try {
      final session = await WalletSelectionController.capture();
      final summary = await WalletSelectionController.readSummary(session);
      if (_app.sessionProjection.publishSummary(
        stamp,
        session: session,
        latestSession: WalletSelectionController.latest,
        summary: summary,
      )) {
        _notify();
      }
    } catch (_) {
      // An unread summary never invents an ordinal or enables setup.
    }
  }

  void retire() {
    ++_passphraseEpoch;
    _passphraseId = null;
    if (_app.passphraseAccounts.presented) {
      unawaited(_app.passphraseAccounts.cancelAndRelease());
    }
  }

  void dispose() {
    ++_passphraseEpoch;
    final passphraseId = _passphraseId;
    _passphraseId = null;
    if (passphraseId != null && !_app.passphraseAccounts.presented) {
      unawaited(_app._passphrase.cancel(passphraseId).catchError((_) {}));
    }
  }

  void clearClosing() {
    _closingPassphrasePresentation = false;
  }
}
