part of 'app_controller.dart';

/// Owns the one live account QR or receive address for the selected wallet.
/// AppController coordinates the shared operation lease and route exit.
final class _AccountReveal {
  _AccountReveal(this._app, this._client, this._notify);

  final AppController _app;
  final AccountClient _client;
  final VoidCallback _notify;
  StreamSubscription<String>? _privacySubscription;
  _PrivateRead? _read;
  Future<void>? _cleanup;
  bool _returnHomeAfterCleanup = false;
  bool acknowledged = false;
  AccountDisplay? display;
  AccountDisplay? _pendingDisplay;
  AppMessage? message;
  String? _id;
  int _epoch = 0;
  bool _showReceiveAddress = false;
  bool _receiveAddressOpening = false;
  bool _receivePostQuantum = false;
  bool _leavingForScan = false;

  _PrivateRead? get read => _read;
  int get epoch => _epoch;
  bool get hasOperation => _id != null;
  bool get returnHomeAfterCleanup => _returnHomeAfterCleanup;

  bool get busy =>
      _app._privateOwner.isKind(PrivateOperationKind.account) &&
      (closing || display == null);
  bool get biometricPolicyChanged => isBiometricPolicyChangeAppMessage(message);
  bool get closing =>
      _app._privateOwner.isKind(PrivateOperationKind.account) &&
      _app._privateOwner.current!.phase == PrivateOperationPhase.closing;
  AppMessage get _expiredMessage => accountPostQuantumKeysAvailable
      ? AppMessage.accountDisplayChoiceExpired
      : AppMessage.accountDisplayExpired;

  String? get displayId {
    final display = this.display;
    return !_app._disposed &&
            _app._active &&
            _app.stage == AppStage.accountReveal &&
            !busy &&
            !closing &&
            display != null &&
            !display.isClosed &&
            _read?.id == _id
        ? _id
        : null;
  }

  void listenForRevocation() {
    _privacySubscription = _client.privacyRevocations.listen((id) {
      if (!_app._disposed &&
          _app.stage == AppStage.accountReveal &&
          id == _id) {
        unawaited(_app.closeAccountReveal());
      }
    });
  }

  bool get isPublicGuide =>
      !_showReceiveAddress &&
      !acknowledged &&
      message == null &&
      !hasOperation &&
      _read == null &&
      _pendingDisplay == null &&
      display == null &&
      _app._privateOwner.current == null;

  bool get showingReceiveAddress => _showReceiveAddress;

  /// My address shows the post-quantum address instead of the shielded one.
  bool get receivePostQuantum => _showReceiveAddress && _receivePostQuantum;

  /// Connect Vizor Wallet offers the account QR with post-quantum keys
  /// beside the shielded-only one, under the same conditions.
  bool get accountPostQuantumKeysAvailable => !_showReceiveAddress;

  /// Done, Back or a revocation left the page. Its private pixels are already
  /// gone and only native cleanup remains, so the shell shows the page it
  /// opened from at once. Leaving for the scanner keeps the concealed page.
  bool get leaving =>
      _app.stage == AppStage.accountReveal &&
      closing &&
      _returnHomeAfterCleanup &&
      !_leavingForScan;

  bool get waitingForReceiveAddress =>
      _app.stage == AppStage.accountReveal &&
      _showReceiveAddress &&
      _receiveAddressOpening &&
      busy;

  bool get canOpen =>
      !_app.homeConnectionBlocked &&
      !_app.busy &&
      _app.hasLockedVault &&
      _app.hasAccountContextName &&
      _app.stage == AppStage.shell &&
      !_app._setupCleanupFault;

  void open({required bool receiveAddress}) {
    if (!canOpen) return;
    if (_app.requests.hasOwner) {
      unawaited(
        _app._retireSigningOwnerThen(
          () => open(receiveAddress: receiveAddress),
        ),
      );
      return;
    }
    _app._newPrivateRoute();
    _showReceiveAddress = receiveAddress;
    _receiveAddressOpening = receiveAddress;
    _receivePostQuantum = false;
    acknowledged = false;
    message = null;
    _app._dispatch(AppEvent.openAccount);
    _notify();
    if (receiveAddress) unawaited(reveal());
  }

  /// One display carries both addresses, so a switch only changes which one is
  /// painted. The shielded address stays the same until Rotate.
  void selectReceiveAddress({required bool postQuantum}) {
    if (!_showReceiveAddress ||
        _receivePostQuantum == postQuantum ||
        _app.busy ||
        _app.homeConnectionBlocked) {
      return;
    }
    _receivePostQuantum = postQuantum;
    _notify();
  }

  Future<void> rotateReceiveAddress() async {
    if (!_showReceiveAddress ||
        _receivePostQuantum ||
        display == null ||
        _app.busy ||
        _app.homeConnectionBlocked) {
      return;
    }
    final route = _app._state.stamp;
    await _app.closeAccountReveal(returnHome: false);
    if (_app._state.stamp == route) await reveal();
  }

  bool get leavingForScan => _leavingForScan;

  void cancelScanHandoff() {
    if (!_leavingForScan) return;
    _leavingForScan = false;
    _returnHomeAfterCleanup = true;
  }

  Future<void> checkFromReceiveAddress() async {
    if (_leavingForScan ||
        closing ||
        !_app.isActive ||
        !_showReceiveAddress ||
        _app.stage != AppStage.accountReveal ||
        _app.homeConnectionBlocked) {
      return;
    }
    // Closing the disclosure can republish the same session at a new revision.
    final wallet = _app.walletPresentationEpoch;
    final identity = _app._walletIdentity;
    final route = _app._state.stamp;
    _leavingForScan = true;
    await _app.closeAccountReveal(returnHome: false);
    final proceed = _leavingForScan && !returnHomeAfterCleanup;
    _leavingForScan = false;
    if (_app._disposed || _app._state.stamp != route) return;
    if (proceed &&
        _app.isActive &&
        wallet == _app.walletPresentationEpoch &&
        identity == _app._walletIdentity) {
      await _app._scans.openUnifiedScan(
        purpose: UnifiedScanPurpose.address,
        fromReceiveAddress: route,
      );
    }
    // Refusal leaves the original, now concealed route in place. Never unwind
    // a newer scan, wallet entry or cleanup fault.
    if (!_app._disposed && _app._dispatch(AppEvent.closeAccount, from: route)) {
      _notify();
      if (_app._inventoryReads.foregroundDeferred) {
        await _app._inventoryReads.drain(routeExit: true);
      }
    }
  }

  void acknowledge(bool value) {
    if (_app.busy ||
        biometricPolicyChanged ||
        _app.stage != AppStage.accountReveal ||
        display != null) {
      return;
    }
    acknowledged = value;
    _notify();
  }

  /// Shows the account QR, or My address. [includePostQuantumKeys] asks for the account
  /// QR with post-quantum keys, which only Connect Vizor Wallet offers.
  Future<void> reveal({bool includePostQuantumKeys = false}) async {
    if (_app.busy ||
        biometricPolicyChanged ||
        !_app.hasLockedVault ||
        !_app.hasAccountContextName ||
        (includePostQuantumKeys && !accountPostQuantumKeysAvailable) ||
        (!acknowledged && !_showReceiveAddress) ||
        (_showReceiveAddress && _app.homeConnectionBlocked) ||
        _app.stage != AppStage.accountReveal ||
        display != null ||
        _app._setupCleanupFault) {
      return;
    }
    final lease = _app._beginOperation(PrivateOperationKind.account);
    if (lease == null) return;
    final epoch = ++_epoch;
    final id = newPrivateOperationId();
    final entryRoute = _app._state.stamp;
    final read = _PrivateRead(id, lease);
    _read = read;
    _id = id;
    message = null;
    _app._consumeSetupCompletedMessage();
    _notify();
    try {
      if (_app._disposed || epoch != _epoch || !_app._active) return;
      final account = _client;
      final result = await NativeOutcome.capture(() {
        if (includePostQuantumKeys) {
          if (account is QuantumStorageAccountClient) {
            return account.revealPostQuantumAccount(id);
          }
          throw const NativeFailure('account_unavailable');
        }
        if (!_showReceiveAddress) return account.reveal(id);
        if (account is ReceiveAddressAccountClient) {
          return account.revealReceiveAddress(id);
        }
        throw const NativeFailure('account_unavailable');
      }, operation: NativeOperation.account);
      final display = result.valueOrThrow;
      if (_showReceiveAddress != (display.receiveAddress != null) ||
          display.carriesPostQuantumKeys != includePostQuantumKeys) {
        display.close();
        throw const NativeFailure('invalid_account_display');
      }
      if (_app._disposed ||
          epoch != _epoch ||
          _app.stage != AppStage.accountReveal) {
        display.close();
        return;
      }
      _pendingDisplay = display;
      // Keep a completed viewing disclosure hidden while the scene is inactive.
      while (!_app._disposed && epoch == _epoch && !_app._active) {
        _app._resume ??= Completer<void>();
        await _app._resume!.future;
      }
      if (identical(_pendingDisplay, display)) {
        _pendingDisplay = null;
      }
      if (_app._disposed ||
          epoch != _epoch ||
          !_app._active ||
          _app.stage != AppStage.accountReveal) {
        display.close();
        return;
      }

      this.display = display;
      if (_showReceiveAddress) _receiveAddressOpening = false;
    } on NativeFailure catch (failure) {
      if (!_app._disposed && epoch == _epoch) {
        if (const {
          'vault_cancelled',
          'vault_inactive',
          'vault_context_changed',
        }.contains(failure.code)) {
          await _app._refreshContextAfterRefusal();
          if (_app._disposed || epoch != _epoch) return;
        }
        if (NativeFailureInfo(failure).deferred) {
          message = null;
          return;
        }
        if (failure is CustodyFault) _app._ownCustodyFault ??= failure;
        if (failure.code == 'vault_storage') _app._setupCleanupFault = true;
        final policyChange = BiometricPolicyChange.fromCode(failure.code);
        if (policyChange != null) {
          _app._walletSettings.advanceSecurityRevision();
        }
        message = policyChange != null
            ? biometricPolicyChangeAppMessage(policyChange)
            : switch (failure.code) {
                'vault_expired' => _expiredMessage,
                // A post-quantum reveal refused for its viewing context or
                // selection is unavailable now, not a sign of damaged custody.
                'vault_unavailable' || 'vault_denied'
                    when includePostQuantumKeys || _showReceiveAddress =>
                  AppMessage.accountRevealActive,
                'vault_denied' || 'vault_cancelled' =>
                  failure.diagnostic == null
                      ? null
                      : AppMessage.accountRevealActive,
                'vault_storage' => AppMessage.custodyCleanupUncertain,
                _ =>
                  failure is CustodyFault
                      ? AppMessage.accountRevealStorage
                      : AppMessage.accountRevealActive,
              };
      } else if (failure is CustodyFault) {
        await _app._latePrivateFault(read, failure);
      }
    } catch (_) {
      if (!_app._disposed && epoch == _epoch) {
        message = AppMessage.accountRevealActive;
      }
    } finally {
      if (!_app._disposed && epoch == _epoch) {
        if (display == null) {
          await _app.closeAccountReveal(returnHome: false, message: message);
          if (!_app._disposed &&
              _app._state.stamp == entryRoute &&
              _showReceiveAddress) {
            _receiveAddressOpening = false;
            _notify();
          }
        } else {
          _notify();
        }
      }
      read.presented();
    }
  }

  void presentationShown(String id, AccountDisplay display) {
    if (_app._disposed ||
        _app.stage != AppStage.accountReveal ||
        _id != id ||
        !identical(this.display, display)) {
      return;
    }
    var changed = false;
    if (_app.connectionIntroductionPending) {
      _app.connectionIntroductionPending = false;
      changed = true;
    }
    if (_app.recoveryMessage == AppMessage.accountDisplayFailed) {
      _app.recoveryMessage = null;
      changed = true;
    }
    if (changed) _notify();
  }

  Future<void> joinClose({
    required bool returnHome,
    required AppMessage? message,
  }) {
    _returnHomeAfterCleanup |= returnHome;
    if (message != null) this.message = message;
    return _cleanup ?? Future<void>.value();
  }

  ({Completer<void> done, int epoch, String? id, _PrivateRead? read})
  beginClose({required bool returnHome, required AppMessage? message}) {
    _returnHomeAfterCleanup = returnHome;
    final done = Completer<void>();
    _cleanup = done.future;
    final id = _id;
    // Closing an already hidden page is public navigation, not a replacement
    // protected read. Keep its last retired reply eligible for fault handling.
    final epoch = id == null ? _epoch : ++_epoch;
    final read = _read?.id == id && id != null ? _read : null;
    if (id != null) _read = read;
    if (read != null) {
      read.cleanup = done.future;
      read.cleanupEpoch = epoch;
      read.cleanupRoute = _app._privateRouteEpoch;
    }
    _id = null;

    _clearDisplays();
    _app._resume?.complete();
    _app._resume = null;
    acknowledged = false;
    this.message = message;

    return (done: done, epoch: epoch, id: id, read: read);
  }

  Future<void> cancel(String id) => _client.cancel(id);

  void invalidate() => ++_epoch;

  void _clearDisplays() {
    display?.close();
    display = null;
    _pendingDisplay?.close();
    _pendingDisplay = null;
  }

  void dispose() {
    unawaited(_privacySubscription?.cancel());

    _clearDisplays();
    final id = _id;
    _id = null;
    if (id != null) {
      // Native retains its privacy cover until the replacement frame hides QR.
      // If no frame can be observed during engine teardown, do not acknowledge.
      unawaited(() async {
        try {
          await _app._waitForHiddenFrame();
          await _client.cancel(id);
        } catch (_) {
          /* Native custody stays blocked until lifecycle teardown. */
        }
      }());
    }
  }

  Future<void> closeAccountReveal({
    bool returnHome = true,
    AppMessage? message,
  }) {
    if (closing) {
      return joinClose(returnHome: returnHome, message: message);
    }
    if (_app.stage != AppStage.accountReveal && !hasOperation) {
      return Future<void>.value();
    }
    final lease = _app._privateOwner.isKind(PrivateOperationKind.account)
        ? _app._privateOwner.current
        : null;
    if (lease != null) _app._privateOwner.close(lease);
    final route = _app._state.stamp;
    final (:done, :epoch, :id, :read) = beginClose(
      returnHome: returnHome,
      message: message,
    );

    if (!_app._disposed) _notify();
    unawaited(() async {
      try {
        if (id != null) {
          await _app._waitForHiddenFrame();
          await cancel(id);
        }
      } catch (_) {
        _app._setupCleanupFault = true;
      }
      _app._settleOperation(lease, PrivateCloseOutcome.released);
      if (!_app._disposed && epoch == this.epoch) {
        if (returnHomeAfterCleanup) {
          if (this.message == AppMessage.accountDisplayFailed) {
            _app.recoveryMessage = this.message;
          }
          _app._dispatch(AppEvent.closeAccount, from: route);
        }
        _app._blockAfterCleanup();
        if (_app._setupCleanupFault) {
          _app.recoveryMessage = AppMessage.custodyCleanupUncertain;
        }
        _notify();
        if (_app._inventoryReads.foregroundDeferred) {
          await _app._inventoryReads.drain(routeExit: true);
        }
      }
      read?.presented();
      done.complete();
    }());
    return done.future;
  }
}
