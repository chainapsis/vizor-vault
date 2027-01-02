part of 'shared_request_controller.dart';

extension _RequestApproval on SharedRequestController {
  void _publishResponse(
    _SharedRequestOperation current,
    SharedSpendResponse pending, {
    required int generation,
    required String operationId,
    SharedReviewReady? review,
  }) {
    if (!_matchesResponseAuthority(
          current,
          pending,
          generation: generation,
          operationId: operationId,
          allowClosing: false,
        ) ||
        !_active) {
      throw const NativeFailure('invalid_shared_spend_response');
    }

    final presentedReview = review ?? _review;
    if (presentedReview is! SharedRoundReviewReady ||
        !pending.matchesProjection(presentedReview.review)) {
      throw const NativeFailure('invalid_shared_spend_response');
    }
    current.retention = current.retention.published(presentedReview);
    current.finishResult = pending;
    current.displayId = pending.displayId;
    current.roundBinding = null;
    current.session = null;
    _review = presentedReview;
    _response = pending;
    _responseCompletedNormally = false;
    _responseSource?.close();
    _responseSource = SharedResponseFrameSource(
      service: _service,
      response: pending,
    );
    phase = RequestPhase.responded;
    _notify();
  }

  bool _matchesResponseAuthority(
    _SharedRequestOperation current,
    SharedSpendResponse pending, {
    required int generation,
    required String operationId,
    required bool allowClosing,
  }) =>
      !_disposed &&
      identical(_operation, current) &&
      current.id == operationId &&
      pending.id == operationId &&
      (allowClosing || current.cleanup == null) &&
      (_generation == generation ||
          (allowClosing &&
              current.cleanup != null &&
              current.cleanupGeneration == generation + 1));

  Future<void> _approve() async {
    final current = _operation;
    final frozen = _review;
    if (!canApprove || current == null || frozen == null) return;

    final generation = _generation;
    final operationId = current.id;
    final presentation = _approvalPresentation = Completer<void>();

    phase = RequestPhase.authorizing;
    message = null;
    // Native independently bounds authentication and signing work.
    _notify();

    try {
      current.readReturn = ProtectedReadReturn.pending;
      final raw = _service.finish(operationId, frozen.binding);
      current.finishRpc = raw;
      unawaited(
        raw.then<void>(
          (pending) {
            if (!_matchesResponseAuthority(
              current,
              pending,
              generation: generation,
              operationId: operationId,
              allowClosing: true,
            )) {
              return;
            }
            _recordProtectedReadReturn(current);
            current.finishResult = pending;
            current.displayId = pending.displayId;
            if (current.cleanup != null) _markUnconfirmedResponse(current);
          },
          onError: (Object failure, StackTrace stackTrace) {
            _recordProtectedReadReturn(current, failure: failure);
            unawaited(_lateFailure(current, failure));
          },
        ),
      );
      final outcome = await Future.any<_FinishOutcome>([
        raw.then<_FinishOutcome>(
          _FinishCompleted.new,
          onError: (Object failure, StackTrace stackTrace) =>
              _FinishFailed(failure, stackTrace),
        ),
        current.cleanupStarted.future.then<_FinishOutcome>(
          (_) => const _FinishClosing(),
        ),
      ]);
      if (outcome is _FinishClosing) return;
      if (outcome case _FinishFailed(:final failure, :final stackTrace)) {
        Error.throwWithStackTrace(failure, stackTrace);
      }
      final pending = (outcome as _FinishCompleted).response;
      if (current.cleanup != null) {
        _markUnconfirmedResponse(current);
        return;
      }
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null) {
        _markUnconfirmedResponse(current);
        return;
      }
      if (!identical(_review, frozen) ||
          !_matchesResponseAuthority(
            current,
            pending,
            generation: generation,
            operationId: operationId,
            allowClosing: false,
          )) {
        throw const NativeFailure('invalid_shared_spend_response');
      }

      _publishResponse(
        current,
        pending,
        generation: generation,
        operationId: operationId,
      );
    } catch (failure) {
      _recordProtectedReadReturn(current, failure: failure);
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current)) {
        final timedOut =
            failure is NativeFailure &&
            NativeFailureInfo(failure).kind == NativeFailureKind.expired;
        final retryable =
            timedOut ||
            failure is NativeFailure &&
                (failure.code == 'cancelled' || failure.code == 'inactive');
        if (retryable &&
            identical(_review, frozen) &&
            current.cleanup == null) {
          _approvalAttempt++;
          phase = RequestPhase.reviewing;
          message = timedOut
              ? SharedRequestController.approvalTimedOutMessage
              : null;
          _notify();
          return;
        }
        _recordFailure(failure);
        await close(message: _failureMessage(failure, signing: true));
      }
    } finally {
      if (!presentation.isCompleted) presentation.complete();
      if (identical(_approvalPresentation, presentation)) {
        _approvalPresentation = null;
      }
    }
  }

  Future<void> _hideResponse({bool completedNormally = false}) async {
    final current = _operation;
    final shown = _response;
    if (_disposed ||
        current == null ||
        current.cleanup != null ||
        phase != RequestPhase.responded ||
        shown == null) {
      return;
    }
    if (completedNormally) {
      _hasUnconfirmedResponse = false;
      _unconfirmedMessage = SharedRequestController.unconfirmedResponseMessage;
      _responseCompletedNormally = true;
    } else {
      _markUnconfirmedResponse(current);
    }

    _response = null;
    _review = null;
    _responseSource?.close();
    _responseSource = null;
    current.session = null;
    current.finishRpc = null;
    current.finishResult = null;
    current.displayId = null;
    phase = RequestPhase.idle;
    _notify();
    current.concealPending = true;
    try {
      await _service.concealResponse(current.id, shown.displayId);
    } catch (failure) {
      _endConceal(current);
      _recordFailure(failure);
      await close(message: _failureMessage(failure));
      return;
    }
    _endConceal(current);
  }

  /// Native settles a delayed hide before replying; the next close is a new
  /// wait with its own notice.
  void _endConceal(_SharedRequestOperation current) {
    final delayed = current.cleanupDelayed && current.cleanup == null;
    current.concealPending = false;
    if (delayed) {
      current.cleanupDelayed = false;
      _notify();
    }
  }

  Future<void> _responsePresentationUnavailable({
    required String operationId,
    required String displayId,
    required ResponseFailureBoundary boundary,
    required NativeFailure failure,
  }) {
    final current = _operation;
    final shown = _response;
    if (_disposed ||
        current == null ||
        current.cleanup != null ||
        phase != RequestPhase.responded ||
        shown == null ||
        current.id != operationId ||
        shown.id != operationId ||
        shown.displayId != displayId) {
      return Future<void>.value();
    }
    _recordFailure(failure);
    _responseFailureBoundary = boundary;
    _responseFailureCode = _boundedResponseFailureCode(failure.code);
    return close(
      message: const ControllerMessage(ControllerMessageCode.responseHidden),
    );
  }

  Future<void> _redisplayResponse() async {
    if (!canRedisplayResponse) return;
    final current = _operation!;
    final generation = _generation;
    final operationId = current.id;
    phase = RequestPhase.verifying;
    _notify();
    try {
      final retainedReview = current.retention.redisplayReview;
      if (retainedReview == null) {
        throw const NativeFailure('invalid_shared_spend_response');
      }
      final pending = await _service.redisplayResponse(current.id);
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null ||
          !_active) {
        return;
      }

      if (!_matchesResponseAuthority(
        current,
        pending,
        generation: generation,
        operationId: operationId,
        allowClosing: false,
      )) {
        throw const NativeFailure('invalid_shared_spend_response');
      }
      _publishResponse(
        current,
        pending,
        generation: generation,
        operationId: operationId,
        review: retainedReview,
      );
    } catch (failure) {
      if (identical(_operation, current) && current.cleanup == null) {
        if (failure is NativeFailure && failure.code == 'inactive') {
          phase = RequestPhase.idle;
          _notify();
          return;
        }
        await _closeFailedAttempt(current, failure);
      }
    }
  }

  void _recordProtectedReadReturn(
    _SharedRequestOperation current, {
    Object? failure,
  }) {
    if (_disposed ||
        current.readReturn != ProtectedReadReturn.pending ||
        (!identical(_operation, current) &&
            current.cleanupGeneration != _generation)) {
      return;
    }
    current.readReturn =
        failure is NativeFailure && NativeFailureInfo(failure).deferred
        ? ProtectedReadReturn.notAdmitted
        : ProtectedReadReturn.returned;
    if (current.readReturn == ProtectedReadReturn.returned) {
      ++_protectedReadSerial;
    }
  }

  void _markUnconfirmedResponse(_SharedRequestOperation? current) {
    if (!_hasUnconfirmedResponse ||
        current?.unconfirmedAttentionIssued == false) {
      _unconfirmedAttentionOccurrence = Object();
    }
    current?.unconfirmedAttentionIssued = true;
    _hasUnconfirmedResponse = true;
    _responseCompletedNormally = false;
    if (current != null) _unconfirmedMessage = current.unconfirmedMessage;
  }
}
