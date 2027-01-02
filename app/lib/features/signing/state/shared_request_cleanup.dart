part of 'shared_request_controller.dart';

extension _RequestCleanup on SharedRequestController {
  Future<PrivateCloseOutcome> _closeUnifiedSelection(
    SharedRequestAdoption adoption, {
    NativeFailure? failure,
  }) async {
    final current = adoption._operation;
    if (!_disposed &&
        identical(_operation, current) &&
        current.cleanup != null) {
      await current.cleanup;
    } else if (!_disposed &&
        identical(_operation, current) &&
        _generation == adoption._generation) {
      final terminalCode = adoption._terminalCode;
      final visibleFailure = terminalCode == null
          ? failure
          : NativeFailure(terminalCode);
      if (visibleFailure != null) _recordVisibleFailure(visibleFailure);
      await close(
        message: visibleFailure == null
            ? null
            : _failureMessage(visibleFailure),
        terminal: true,
      );
    }
    return _settledOutcome ?? PrivateCloseOutcome.failed;
  }

  Future<void> _closeFailedAttempt(
    _SharedRequestOperation current,
    Object failure,
  ) {
    _recordFailure(failure);
    if (current.canonicalRound &&
        current.retention is RetainedRoundResponse &&
        current.displayId == null &&
        current.session == null &&
        current.roundBinding == null) {
      final info = failure is NativeFailure ? NativeFailureInfo(failure) : null;
      if (info?.kind != NativeFailureKind.expired && info?.cancelled != true) {
        // No new scan or display was admitted by Dart. Only retry after a
        // known refusal. A malformed reply may hide an admitted native stage
        // whose handle we cannot safely cancel.
        current.preserveConcealedResponse = true;
        if (info?.deferred != true &&
            info?.failure.code != 'camera_permission') {
          _cleanupFault = true;
        }
      }
    }
    return close(message: _failureMessage(failure));
  }

  Future<void> _close({ControllerMessage? message, bool terminal = false}) {
    final current = _operation;
    if (current?.cleanup case final pending?) {
      if (terminal) current!.terminalCleanup = true;
      return pending;
    }
    if (!terminal &&
        message != null &&
        current?.retention is RetainedRoundResponse &&
        _response == null) {
      // A failed successor makes the concealed verified response the recovery
      // surface again. A plain close is user cancellation and deliberately
      // preserves the completed state instead.
      _responseCompletedNormally = false;
    }
    if (!terminal &&
        phase == RequestPhase.idle &&
        current != null &&
        current.canonicalRound &&
        current.retention.holdsOwner &&
        current.session == null &&
        current.roundBinding == null) {
      // A failed successor stage has already retired its request while
      // preserving the retained response. Closing that failed
      // request is presentation-only; lifecycle and context exits use the
      // explicit terminal path below to retire the logical owner.
      _settledOutcome = PrivateCloseOutcome.retainedResponse;
      return Future<void>.value();
    }
    if (phase == RequestPhase.responded ||
        _response != null ||
        current?.finishResult != null) {
      _markUnconfirmedResponse(current);
    }
    if (current != null || phase == RequestPhase.permission) ++_generation;
    _wake();
    _inactiveEvent = null;
    _review = null;
    _response = null;
    _responseSource?.close();
    _responseSource = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    // Keep the capture explanation on this route. The separate unconfirmed
    // response notice still advises checking the wallet before signing again.
    this.message =
        _hasUnconfirmedResponse &&
            message != SharedRequestController.captureMessage
        ? unconfirmedResponseMessageForCurrent
        : message;

    if (current == null) {
      _settledOutcome = _cleanupFault || _custodyFault != null
          ? PrivateCloseOutcome.failed
          : PrivateCloseOutcome.released;
      phase = _cleanupFault || _custodyFault != null
          ? RequestPhase.blocked
          : RequestPhase.idle;
      _notify();
      return Future<void>.value();
    }

    final done = Completer<void>();
    current.terminalCleanup = terminal;
    current.cleanup = done.future;
    current.cleanupGeneration = _generation;
    current.cleanupStarted.complete();
    phase = RequestPhase.closing;
    _notify();
    unawaited(Future<void>.microtask(() => _cleanup(current, done)));
    return done.future;
  }

  Future<void> _cleanup(
    _SharedRequestOperation current,
    Completer<void> done,
  ) async {
    var failed = false;
    var retainOwner = false;
    var terminalAttempted = false;
    try {
      final session = current.session;
      final roundBinding = current.roundBinding;
      if (current.terminalCleanup) {
        terminalAttempted = true;
        await _service.terminate(current.id);
      } else if (session != null) {
        final outcome = await _service.cancel(
          current.id,
          handle: session.handle,
        );
        retainOwner = outcome.retained;
      } else if (current.canonicalRound &&
          !current.terminalCleanup &&
          roundBinding != null) {
        retainOwner = await _service.cancelReview(current.id, roundBinding);
      } else if (current.preserveConcealedResponse) {
        retainOwner = true;
      } else if (current.canonicalRound) {
        await _service.terminate(current.id);
      } else {
        final outcome = await _service.cancel(current.id);
        retainOwner = outcome.retained;
      }
    } catch (_) {
      failed = true;
    }
    try {
      await _hiddenFrame();
    } catch (_) {
      failed = true;
    }

    // Native cancellation can deliberately suppress the pending finish reply.
    // The frame wait above gives an already-issued reply a chance to publish
    // its display ID, but cleanup never waits on that potentially silent RPC.
    if (current.finishRpc != null) await Future<void>.delayed(Duration.zero);
    if (current.finishResult != null) _markUnconfirmedResponse(current);

    if (current.selectedPresentation) {
      try {
        await _confirmSelectedPresentation(current);
      } catch (_) {
        failed = true;
      }
    }

    // A terminal close can arrive while a nonterminal stage or review
    // cancellation is awaiting native cleanup. Retire the exact logical owner
    // before publishing any retained-owner state.
    if (current.terminalCleanup) {
      retainOwner = false;
      if (!terminalAttempted) {
        terminalAttempted = true;
        try {
          await _service.terminate(current.id);
        } catch (_) {
          failed = true;
        }
      }
    }
    if (failed) _cleanupFault = true;
    if (identical(_operation, current)) {
      _operation = !failed && retainOwner
          ? (_SharedRequestOperation(current.id)
              ..canonicalRound = true
              ..retention = current.retention.retainedByNative()
              ..preserveConcealedResponse =
                  _cleanupFault && current.preserveConcealedResponse
              ..unconfirmedMessage = current.unconfirmedMessage)
          : null;
    }
    _custodyFault ??= current.terminalFault;
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    if (_cleanupFault) {
      message = SharedRequestController.cleanupMessage;
    } else if (_hasUnconfirmedResponse &&
        message != SharedRequestController.captureMessage) {
      message = unconfirmedResponseMessageForCurrent;
    } else if (_custodyFault != null) {
      message = SharedRequestController.walletAccessMessage;
    }
    _recordProtectedReadReturn(current);
    _settledOutcome = _cleanupFault || _custodyFault != null
        ? PrivateCloseOutcome.failed
        : _operation == null
        ? PrivateCloseOutcome.released
        : PrivateCloseOutcome.retainedResponse;
    _notify();
    done.complete();
  }

  void _recordFailure(Object failure) {
    if (failure is NativeFailure) {
      if (BiometricPolicyChange.fromCode(failure.code) != null) {
        if (BiometricPolicyChange.fromCode(_responseFailureCode ?? '') ==
            null) {
          ++_biometricPolicyChangeSerial;
        }
        _responseFailureCode = failure.code;
        _supportDiagnostic = null;
        return;
      }
      _supportDiagnostic ??= failure.diagnostic;
      _responseFailureCode ??= _boundedResponseFailureCode(failure.code);
    }
    if (failure is CustodyFault) _custodyFault ??= failure;
    if (failure is NativeFailure &&
        NativeFailureInfo(failure).kind == NativeFailureKind.storage) {
      _cleanupFault = true;
    }
  }

  void _recordVisibleFailure(NativeFailure failure) {
    _recordFailure(failure);
    _supportDiagnostic = failure.diagnostic;
    _responseFailureCode = _boundedResponseFailureCode(failure.code);
  }

  String _boundedResponseFailureCode(String code) =>
      _responseFailureCodes.contains(code) ? code : 'response_unavailable';

  Future<void> _lateFailure(
    _SharedRequestOperation current,
    Object failure,
  ) async {
    if (_disposed ||
        current.cleanupGeneration != _generation ||
        (failure is! CustodyFault && !current.awaitingNativeFailure)) {
      return;
    }
    if (failure is CustodyFault) current.terminalFault ??= failure;
    await current.cleanup;
    if (_disposed ||
        _operation != null ||
        current.cleanupGeneration != _generation) {
      return;
    }
    if (current.revokedWhileSigning &&
        failure is NativeFailure &&
        BiometricPolicyChange.fromCode(failure.code) != null) {
      _recordFailure(failure);
    }
    _custodyFault ??= current.terminalFault;
    if (failure is NativeFailure &&
        failure is! CustodyFault &&
        NativeFailureInfo(failure).kind == NativeFailureKind.storage) {
      _cleanupFault = true;
    }
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    message = _cleanupFault
        ? SharedRequestController.cleanupMessage
        : _custodyFault != null
        ? SharedRequestController.walletAccessMessage
        : message == SharedRequestController.captureMessage
        ? SharedRequestController.captureMessage
        : current.revokedWhileSigning
        ? _failureMessage(failure, signing: true)
        : const ControllerMessage(ControllerMessageCode.requestClosed);
    _notify();
  }

  void _acceptVerifiedWalletLock() {
    if (!canAcceptVerifiedRetirement) {
      throw const NativeFailure('vault_storage');
    }
    ++_generation;
    _hasUnconfirmedResponse = false;
    _unconfirmedMessage = SharedRequestController.unconfirmedResponseMessage;
    _responseCompletedNormally = false;
    _review = null;
    _response = null;
    _responseSource?.close();
    _responseSource = null;
    _supportDiagnostic = null;
    _responseFailureBoundary = null;
    _responseFailureCode = null;
    _inactiveEvent = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    message = null;
    phase = _custodyFault == null ? RequestPhase.idle : RequestPhase.blocked;
    _notify();
  }
}
