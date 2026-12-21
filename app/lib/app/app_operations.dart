part of 'app_controller.dart';

const _recoveryPresentationFailureCodes = {
  'vault_recovery_interrupted',
  'vault_screen_capture_active',
  'vault_screenshot_taken',
  'vault_recovery_screenshot_exposure',
};
const _phrasePresentationFailureCodes = {
  'vault_phrase_interrupted',
  'vault_screen_capture_active',
  'vault_screenshot_taken',
  'vault_recovery_screenshot_exposure',
};

class _PrivateRead {
  _PrivateRead(this.id, this.lease);
  final String id;
  final PrivateOperationLease lease;
  final presentation = Completer<void>();
  void presented() {
    if (!presentation.isCompleted) presentation.complete();
  }

  ProtectedReadReturn readReturn = ProtectedReadReturn.notAttempted;
  bool inventoryObservationRequested = false;
  Future<void>? cleanup;
  int? cleanupEpoch;
  int? cleanupRoute;
}

/// Public result readiness is independent of native operation settlement.
final class _OperationPresentation {
  _OperationPresentation(Future<void>? destination) {
    ready = destination == null
        ? settled.future
        : Future.wait<void>([settled.future, destination]).then((_) {});
  }
  final settled = Completer<void>();
  late final Future<void> ready;
  void complete() {
    if (!settled.isCompleted) settled.complete();
  }
}

extension _PrivateOperations on AppController {
  CredentialContext _credentialContext(CredentialFlow flow) {
    final route = _state.stamp;
    final walletEpoch = _walletEntryEpoch;
    final inventoryEpoch = sessionProjection.inventoryEpoch;
    final entry = flow == CredentialFlow.unlock
        ? _inventoryReads.entryPresentation
        : null;
    final lease = _privateOwner.current;
    final selection = WalletSelectionController.latest;
    final number = selectedWalletNumber;
    final review = requests.review;
    final header = review is SharedRoundReviewReady
        ? review.review.isVoting
              ? const CredentialSigningHeader.vote()
              : review.review.totalLeavingZat > 0
              ? CredentialSigningHeader.amount(
                  review.review.network.amount(review.review.totalLeavingZat),
                )
              : const CredentialSigningHeader.request()
        : const CredentialSigningHeader.request();
    return CredentialContext(
      flow,
      vault: number == null || !hasViewingContext || homeWalletName.isEmpty
          ? null
          : CredentialVaultLabel(homeWalletName, number),
      signing: flow == CredentialFlow.signing ? header : null,
      resultPresentation: switch (flow) {
        CredentialFlow.unlock => entry?.ready,
        CredentialFlow.account => _accountRead?.presentation.future,
        CredentialFlow.phrase => _phraseView.read?.presentation.future,
        CredentialFlow.signing => requests.resultPresentation,
        CredentialFlow.setupCreate ||
        CredentialFlow.setupRestore => setupFlow.resultPresentation,
        CredentialFlow.change ||
        CredentialFlow.biometricRemoval ||
        CredentialFlow.signingPolicy ||
        CredentialFlow.networkSwitch ||
        CredentialFlow.removal => _operationPresentations[lease]?.ready,
      },
      accept: (result) {
        if (_disposed ||
            route != _state.stamp ||
            walletEpoch != _walletEntryEpoch ||
            (flow == CredentialFlow.unlock
                ? inventoryEpoch != sessionProjection.inventoryEpoch
                : lease == null || !_operationIsCurrent(lease)) ||
            (WalletSelectionController.latest != selection &&
                WalletSelectionController.latest != result.selectionSession)) {
          return false;
        }
        if (result.outcome == CredentialOutcome.completed) {
          // One checked native terminal receipt publishes the session together
          // with its result, before the purpose caller can render completion.
          if (result.selectionSession case final session?) {
            WalletSelectionController.observe(session);
          }
          if (result.biometricEnrollmentRetired) {
            walletSecurityMessage = AppMessage.biometricPolicyChangedBiometrics;
          }
          entry?.retain();
        }
        return true;
      },
    );
  }

  PrivateOperationLease? _beginOperation(
    PrivateOperationKind kind, {
    Future<void>? resultPresentation,
  }) {
    final lease = _privateOwner.open(kind);
    if (lease != null) {
      _privateOwner.enterNative(lease);
      if (const {
        PrivateOperationKind.passcodeChange,
        PrivateOperationKind.vaultBiometrics,
        PrivateOperationKind.vaultSigningSettings,
        PrivateOperationKind.retirement,
      }.contains(kind)) {
        _operationPresentations[lease] = _OperationPresentation(
          resultPresentation,
        );
      }
    }
    return lease;
  }

  void _settleOperation(
    PrivateOperationLease? lease,
    PrivateCloseOutcome outcome,
  ) {
    if (lease != null) {
      _sessionRetiredOwners.remove(lease);
      _privateOwner.settle(lease, outcome);
      final presentation = _operationPresentations.remove(lease);
      presentation?.complete();
      _discardClosedSessionRequestNotice();
      // An OS sheet can return before its shell operation settles.
      if (_active &&
          (stage == AppStage.loading || stage == AppStage.shell) &&
          _inventoryReads.hasPending) {
        // Settings owns its authoritative readback before the public result
        // settles. An inventory read must not make that readback unavailable.
        unawaited(
          (presentation?.ready ?? Future<void>.value()).then((_) {
            if (!_disposed &&
                _active &&
                (stage == AppStage.loading || stage == AppStage.shell)) {
              return _inventoryReads.drain();
            }
          }),
        );
      }
    }
  }

  bool get _privateWork =>
      _inventoryReads.authenticating ||
      !_privateOwner.isIdle ||
      _retirement.pending ||
      (requests.hasOwner && !requests.canStart) ||
      addresses.hasOwner ||
      signer.busy;

  void _newPrivateRoute() {
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    _phraseAttemptFailure = null;
    sessionProjection.clearInventoryDiagnostic();
    requests.invalidateRetiredFailures();
    addresses.invalidateRetiredFailures();
  }

  void _blockAfterCleanup() {
    if (_disposed ||
        _privateWork ||
        stage == AppStage.recoveryGuide ||
        stage == AppStage.retirement) {
      return;
    }
    if (custodyFault != null ||
        _setupCleanupFault ||
        requests.hasCleanupFault ||
        addresses.hasCleanupFault) {
      sessionProjection.invalidateObservation();
      displayOwner.invalidate();
      sessionProjection.finishObservationBusy();
      phraseAcknowledged = false;
      accountAcknowledged = false;
      _dispatch(AppEvent.storageFault);
    }
  }

  Future<void> _latePrivateFault(
    _PrivateRead read,
    CustodyFault fault, {
    required bool phrase,
  }) async {
    bool matches() =>
        !_disposed &&
        identical(phrase ? _phraseView.read : _accountRead, read) &&
        read.cleanup != null &&
        read.cleanupEpoch ==
            (phrase ? _phraseView.epoch : _accountReveal.epoch) &&
        read.cleanupRoute == _privateRouteEpoch;
    if (!matches()) return;
    _ownCustodyFault ??= fault;
    await read.cleanup;
    if (!matches()) return;
    _blockAfterCleanup();
    _publishChange();
  }

  Future<void> _retireSigningOwnerThen(VoidCallback continuation) async {
    final route = _state.stamp;
    final outcome = await requests.closePresentation(terminal: true);
    if (_disposed ||
        outcome != PrivateCloseOutcome.released ||
        _state.stamp != route) {
      return;
    }
    await _inventoryReads.drain();
    continuation();
  }
}
