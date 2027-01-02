part of 'shared_request_controller.dart';

extension _RequestIntake on SharedRequestController {
  SharedRequestAdoption _prepareUnifiedSelection(
    SharedSpendScanSession session,
    UnifiedRequestState state,
    UnifiedScanProgress progress, {
    required Future<void> Function() confirmPresentation,
  }) {
    if (_disposed ||
        !_active ||
        _cleanupFault ||
        _custodyFault != null ||
        phase != RequestPhase.idle ||
        _operation != null ||
        session.replacementCandidate) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    ++_generation;
    final current =
        _SharedRequestOperation(session.id, selectedScanHandle: session.handle)
          ..session = session
          ..presentationPending = true
          ..confirmPresentation = confirmPresentation;
    _service.prepareAdoptedSession(session);
    _operation = current;
    return SharedRequestAdoption._(current, _generation, state, progress);
  }

  SharedRequestAdoptionCommit _prepareUnifiedSelectionCommit(
    SharedRequestAdoption adoption,
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !_active ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        phase != RequestPhase.idle) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    return SharedRequestAdoptionCommit._(adoption);
  }

  String? _applyUnifiedSelectedState(
    SharedRequestAdoption adoption,
    SelectedScanSnapshot state,
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        current.session?.id != state.id ||
        current.session?.handle != state.handle ||
        state.revision < adoption._revision) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    if (state.revision == adoption._revision) {
      final terminalPhase = adoption._terminalPhase;
      if (terminalPhase != null &&
          (state.phase != terminalPhase ||
              state.code != adoption._terminalCode)) {
        throw const NativeFailure('invalid_selected_scan_state');
      }
      return adoption._terminalCode;
    }
    adoption._revision = state.revision;
    final terminal = adoption._terminalCode;
    if (terminal != null) {
      if (state.phase != adoption._terminalPhase || state.code != terminal) {
        throw const NativeFailure('invalid_selected_scan_state');
      }
      return terminal;
    }

    switch (state.phase) {
      case SelectedScanPhase.scanning:
        if (adoption._state == UnifiedRequestState.scanReady) {
          throw const NativeFailure('invalid_selected_scan_state');
        }
        _replaceAdoptionProgress(adoption, state.progress!);

        if (phase == RequestPhase.scanning) {
          _applyAdoptedProgress(adoption);
        }
      case SelectedScanPhase.scanReady:
        adoption._state = UnifiedRequestState.scanReady;
        _replaceAdoptionProgress(adoption, state.progress!);

        if (phase == RequestPhase.scanning) {
          _applyAdoptedProgress(adoption);
          phase = RequestPhase.verifying;
          _notify();
          unawaited(
            _completeScanReady(current, handle: current.session!.handle),
          );
        }
      case SelectedScanPhase.error || SelectedScanPhase.revoked:
        adoption._terminalPhase = state.phase;
        adoption._terminalCode ??= state.code!;
        _recordFailure(NativeFailure(adoption._terminalCode!));
    }
    return adoption._terminalCode;
  }

  void _preserveUnifiedSelectedTerminalCause(
    SharedRequestAdoption adoption,
    SelectedScanSnapshot state,
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        current.session?.id != state.id ||
        current.session?.handle != state.handle ||
        (state.phase != SelectedScanPhase.error &&
            state.phase != SelectedScanPhase.revoked) ||
        state.revision < adoption._revision) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    final terminal = adoption._terminalCode;
    if (terminal != null &&
        (state.phase != adoption._terminalPhase || state.code != terminal)) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    adoption._terminalPhase ??= state.phase;
    adoption._terminalCode ??= state.code!;
  }

  void _replaceAdoptionProgress(
    SharedRequestAdoption adoption,
    UnifiedScanProgress progress,
  ) {
    final current = adoption._progress;
    if (progress.uniqueFragments < current.uniqueFragments ||
        progress.expectedFragments != current.expectedFragments) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    adoption._progress = progress;
  }

  void _applyAdoptedProgress(SharedRequestAdoption adoption) {
    if (expectedFragments != 0 &&
        adoption._progress.expectedFragments != expectedFragments) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    if (adoption._progress.uniqueFragments < uniqueFragments) {
      // A direct progress event already advanced the committed request past
      // this selected mailbox snapshot. Keep the newer progress and let the
      // next mailbox revision catch up instead of failing the request.
      return;
    }
    uniqueFragments = adoption._progress.uniqueFragments;
    expectedFragments = adoption._progress.expectedFragments;
    _notify();
  }

  void _commitUnifiedSelection(SharedRequestAdoptionCommit prepared) {
    final adoption = prepared._adoption;
    final current = adoption._operation;
    if (_disposed ||
        !_active ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        phase != RequestPhase.idle) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    _settledOutcome = null;
    _supportDiagnostic = null;
    _responseFailureBoundary = null;
    _responseFailureCode = null;
    _hasUnconfirmedResponse = false;
    _unconfirmedMessage = SharedRequestController.unconfirmedResponseMessage;
    _approvalAttempt = 0;
    uniqueFragments = adoption._progress.uniqueFragments;
    expectedFragments = adoption._progress.expectedFragments;
    message = null;
    phase = adoption._state == UnifiedRequestState.scanning
        ? RequestPhase.scanning
        : RequestPhase.verifying;
    _notify();
    if (adoption._state == UnifiedRequestState.scanReady) {
      unawaited(_completeScanReady(current, handle: current.session!.handle));
    }
  }

  Future<void> _acknowledgeRenderedReview(SharedReviewReady frozen) async {
    final current = _operation;
    if (current == null ||
        !current.presentationPending ||
        current.presentationConfirmation != null ||
        _disposed ||
        !_active ||
        current.cleanup != null ||
        phase != RequestPhase.reviewing ||
        !identical(_review, frozen)) {
      return;
    }
    final generation = _generation;
    try {
      await _hiddenFrame();
      if (_disposed ||
          !_active ||
          !identical(_operation, current) ||
          generation != _generation ||
          current.cleanup != null ||
          !identical(_review, frozen)) {
        return;
      }
      await _confirmSelectedPresentation(current);
      if (_disposed ||
          !_active ||
          !identical(_operation, current) ||
          generation != _generation ||
          current.cleanup != null ||
          !identical(_review, frozen)) {
        return;
      }
      _notify();
    } catch (failure) {
      if (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null) {
        await close(message: _failureMessage(failure), terminal: true);
      }
    }
  }

  Future<void> _confirmSelectedPresentation(_SharedRequestOperation current) {
    if (!current.selectedPresentation || !current.presentationPending) {
      return Future<void>.value();
    }
    final pending = current.presentationConfirmation;
    if (pending != null) return pending;
    final confirm = current.confirmPresentation;
    if (confirm == null) {
      return Future<void>.error(
        const NativeFailure('invalid_scan_presentation_receipt'),
      );
    }
    final confirmation = Future<void>.sync(confirm)
        .timeout(const Duration(seconds: 10))
        .then((_) {
          current.presentationPending = false;
          current.confirmPresentation = null;
        });
    current.presentationConfirmation = confirmation;
    return confirmation;
  }

  Future<void> _start() async {
    if (!canStart) return;
    _settledOutcome = null;
    _supportDiagnostic = null;
    _responseFailureBoundary = null;
    _responseFailureCode = null;
    final generation = ++_generation;
    _hasUnconfirmedResponse = false;
    _unconfirmedMessage = SharedRequestController.unconfirmedResponseMessage;
    _approvalAttempt = 0;
    phase = RequestPhase.permission;
    message = null;
    _notify();

    try {
      final permitted = await _camera.requestPermission();
      while (!_disposed && generation == _generation && !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed || generation != _generation) return;
      if (!permitted) {
        phase = RequestPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraPermissionRequired,
        );
        _notify();
        return;
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        phase = RequestPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraAccessReturnAndRetry,
        );
        _notify();
      }
      return;
    }

    final current =
        _operation ?? _SharedRequestOperation(newPrivateOperationId());
    _operation = current;
    phase = RequestPhase.authenticating;
    _notify();
    try {
      final session = await _service.start(current.id);
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null) {
        return;
      }
      if (session.id != current.id || !session.signingRound) {
        throw const NativeFailure('invalid_shared_spend_session');
      }
      if (session.replacementCandidate) {
        if (!current.canonicalRound || !current.retention.holdsOwner) {
          throw const NativeFailure('invalid_shared_spend_session');
        }
      }
      current.replacementCandidate = session.replacementCandidate;

      current.session = session;
      current.completingScanHandle = null;
      current.scanHiddenAcknowledgementStarted = false;
      // Progress belongs to the physical scan session, not the retained
      // logical owner. A successor scan can replay the existing response or
      // advertise a different fragment count, so it starts from zero even
      // when the owner id is unchanged.
      uniqueFragments = 0;
      expectedFragments = 0;
      phase = RequestPhase.scanning;

      _notify();
    } catch (failure) {
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current)) {
        await _closeFailedAttempt(current, failure);
      }
    }
  }

  void _acceptSelectedCameraResult(
    String operationId,
    String handle,
    Map<String, dynamic> result,
  ) {
    final current = _operation;
    if (_disposed ||
        phase != RequestPhase.scanning ||
        current?.cleanup != null ||
        current?.id != operationId ||
        current?.session?.handle != handle ||
        result['ok'] != false) {
      return;
    }
    final error = result['error'];
    final exactFailure =
        result.length == 2 &&
        error is String &&
        (SharedRequestController._nativeCameraResultCodes.contains(error) ||
            SharedRequestController._wrapperCameraResultCodes.contains(error));
    final supportCode = exactFailure
        ? switch (error) {
            'camera_start_failed' => 'camera_unavailable',
            'camera_result_invalid' => 'invalid_camera_result',
            _ => error,
          }
        : 'invalid_camera_result';
    _responseFailureCode = supportCode;
    unawaited(
      close(
        message: exactFailure && error == 'camera_resource_limit'
            ? SharedRequestController.resourceLimitMessage
            : SharedRequestController.cameraUnavailableMessage,
      ),
    );
  }

  void _acceptEvent(SharedSpendEvent event) {
    final current = _operation;
    if (_disposed || current == null || event.id != current.id) return;
    if (event is SharedSpendCleanupDelayed) {
      // Only a close that is waiting can be delayed. Native repeats the
      // notice when a later close joins the same overdue cleanup.
      if ((current.cleanup != null || current.concealPending) &&
          !current.cleanupDelayed) {
        current.cleanupDelayed = true;
        _notify();
      }
      return;
    }
    if (current.cleanup != null) {
      if (event is SharedSpendRevoked && current.canonicalRound) {
        current.terminalCleanup = true;
      }
      return;
    }

    if (event is SharedSpendError) {
      final signing = phase == RequestPhase.authorizing;
      _recordFailure(event.failure);
      unawaited(
        close(message: _failureMessage(event.failure, signing: signing)),
      );
      return;
    }
    if (event is SharedSpendRevoked) {
      current.revokedWhileSigning = phase == RequestPhase.authorizing;
      if (phase == RequestPhase.authenticating ||
          phase == RequestPhase.verifying ||
          phase == RequestPhase.authorizing) {
        current.awaitingNativeFailure = true;
      }
      unawaited(
        close(
          // A concealed response has no review or scan to cancel. Ordinary
          // close would leave that owner available after native retirement.
          terminal: phase == RequestPhase.idle && current.retention.holdsOwner,
          message: event.cause == SharedSpendRevocationCause.capture
              ? SharedRequestController.captureMessage
              : current.revokedWhileSigning
              ? const ControllerMessage(ControllerMessageCode.signingStopped)
              : const ControllerMessage(ControllerMessageCode.requestClosed),
        ),
      );
      return;
    }

    if (current.completingScanHandle != null &&
        (event is SharedSpendScanProgress || event is SharedSpendScanReady)) {
      if (event is SharedSpendScanReady &&
          event.handle != current.completingScanHandle) {
        unawaited(_rejectCurrentEvent());
      }
      return;
    }

    if (!_active) {
      // Native camera ownership is retained while the privacy cover is up.
      // Coalesce scan progress, and retain the first state-transition event
      // for publication after resume. A later transition supersedes progress.
      if (event is SharedSpendScanProgress) {
        if (_inactiveEvent == null ||
            _inactiveEvent is SharedSpendScanProgress) {
          _inactiveEvent = event;
        }
      } else if (_inactiveEvent == null ||
          _inactiveEvent is SharedSpendScanProgress) {
        _inactiveEvent = event;
      } else {
        unawaited(_rejectCurrentEvent());
      }
      return;
    }

    switch (event) {
      case SharedSpendScanProgress():
        _acceptProgress(current, event);
      case SharedSpendScanReady():
        unawaited(_acceptScanReady(current, event));
      case SharedSpendRevoked():
      case SharedSpendError():
      case SharedSpendCleanupDelayed():
        break;
    }
  }

  void _acceptEventError(Object failure, StackTrace stackTrace) {
    final current = _operation;
    if (_disposed || current == null || current.cleanup != null) return;
    final signing = phase == RequestPhase.authorizing;
    _recordFailure(failure);
    unawaited(close(message: _failureMessage(failure, signing: signing)));
  }

  void _acceptProgress(
    _SharedRequestOperation current,
    SharedSpendScanProgress event,
  ) {
    if (phase != RequestPhase.scanning ||
        current.session == null ||
        event.uniqueFragments < uniqueFragments ||
        (expectedFragments != 0 &&
            event.expectedFragments != expectedFragments)) {
      unawaited(_rejectCurrentEvent());
      return;
    }
    uniqueFragments = event.uniqueFragments;
    expectedFragments = event.expectedFragments;
    current.selectedStateEpoch++;
    // Fragment counts are progress only. Native scanReady is the sole proof
    // that the physical scanner stopped and the request is complete.
    _notify();
  }

  Future<void> _acceptScanReady(
    _SharedRequestOperation current,
    SharedSpendScanReady event,
  ) async {
    if (phase != RequestPhase.scanning ||
        current.session?.handle != event.handle) {
      await _rejectCurrentEvent();
      return;
    }
    phase = RequestPhase.verifying;

    current.selectedStateEpoch++;
    _notify();
    await _completeScanReady(current, handle: event.handle);
  }

  Future<void> _completeScanReady(
    _SharedRequestOperation current, {
    required String handle,
  }) async {
    if (current.completingScanHandle != null) return;
    current.completingScanHandle = handle;
    final generation = _generation;
    final operationId = current.id;
    try {
      await _hiddenFrame();
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          _generation != generation ||
          current.id != operationId ||
          current.cleanup != null ||
          !_active ||
          phase != RequestPhase.verifying) {
        return;
      }
      // Both platform implementations may emit the review synchronously from
      // inside this method before its Future reply reaches Dart.
      current.scanHiddenAcknowledgementStarted = true;
      final outcome = await _service.acknowledgeRoundScanHidden(
        current.id,
        handle,
      );
      // The RPC can finish under the privacy cover. Keep this exact result
      // until resume; closing or replacement still revokes its owner.
      while (!_disposed &&
          identical(_operation, current) &&
          _generation == generation &&
          current.id == operationId &&
          current.cleanup == null &&
          phase == RequestPhase.verifying &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          _generation != generation ||
          current.id != operationId ||
          current.cleanup != null ||
          !_active ||
          phase != RequestPhase.verifying) {
        return;
      }

      switch (outcome) {
        case SharedRoundReviewed(:final ready, :final replaced):
          if (replaced) {
            if (!current.replacementCandidate ||
                !current.canonicalRound ||
                !current.retention.holdsOwner ||
                current.id == ready.id) {
              throw const NativeFailure('invalid_shared_spend_event');
            }
            // A native-validated independent request replaces the prior owner.
          } else if (current.replacementCandidate || current.id != ready.id) {
            throw const NativeFailure('invalid_shared_spend_event');
          }
          current.replacementCandidate = false;
          current.canonicalRound = true;
          current.id = ready.id;
          _acceptReview(current, ready);
        case SharedRoundReplay(:final response):
          final retainedReview = current.retention.redisplayReview;
          if (!current.canonicalRound ||
              retainedReview == null ||
              current.id != response.id) {
            throw const NativeFailure('invalid_shared_spend_response');
          }
          current.replacementCandidate = false;
          current.canonicalRound = true;
          current.id = response.id;
          _publishResponse(
            current,
            response,
            generation: generation,
            operationId: response.id,
            review: retainedReview,
          );
      }
    } catch (failure) {
      if (!_disposed &&
          _generation == generation &&
          current.cleanup == null &&
          identical(_operation, current)) {
        if (failure is NativeFailure) {
          _recordVisibleFailure(failure);
        } else {
          _recordFailure(failure);
        }
        await close(message: _failureMessage(failure));
      }
    }
  }

  void _acceptReview(
    _SharedRequestOperation current,
    SharedRoundReviewReady event,
  ) {
    if (phase != RequestPhase.verifying ||
        !current.scanHiddenAcknowledgementStarted ||
        event.network != _expectedNetwork) {
      unawaited(
        close(
          message: event.network != _expectedNetwork
              ? ControllerMessage.requestNetworkMismatch(
                  switch (event.network) {
                    SpendNetwork.mainnet => ControllerNetworkLabel.mainnet,
                    SpendNetwork.testnet => ControllerNetworkLabel.testnet,
                  },
                )
              : const ControllerMessage(
                  ControllerMessageCode.requestVerificationRescan,
                ),
        ),
      );
      return;
    }
    current.retention = current.retention.reviewAdmitted();

    _review = event;
    current.roundBinding = event.binding;
    current.unconfirmedMessage = event.review.isVoting
        ? SharedRequestController.unconfirmedVotingSignatureMessage
        : SharedRequestController.unconfirmedResponseMessage;
    current.session = null;
    phase = RequestPhase.reviewing;
    _notify();
  }

  Future<void> _rejectCurrentEvent() => close(
    message: const ControllerMessage(
      ControllerMessageCode.requestVerificationRescan,
    ),
  );
}
