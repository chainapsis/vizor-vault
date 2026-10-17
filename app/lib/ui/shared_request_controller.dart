import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/camera_service.dart';
import '../data/custody_fault.dart';
import '../data/native_service.dart';
import '../data/privacy_events.dart';
import '../data/shared_response_frame_source.dart';
import '../data/shared_spend_service.dart';
import '../data/signer_network.dart';
import '../data/spend_review.dart';
import 'request_controller.dart';

Duration Function() _sharedRequestClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

final class _SharedRequestOperation {
  _SharedRequestOperation(this.id);

  final String id;
  final cleanupStarted = Completer<void>();
  SharedSpendScanSession? session;
  bool scanHiddenAcknowledgementStarted = false;
  Future<SharedSpendResponse>? finishRpc;
  SharedSpendResponse? finishResult;
  String? displayId;
  Future<void>? cleanup;
  int? cleanupGeneration;
  bool awaitingNativeFailure = false;
  CustodyFault? terminalFault;
}

sealed class _FinishOutcome {
  const _FinishOutcome();
}

final class _FinishCompleted extends _FinishOutcome {
  const _FinishCompleted(this.response);

  final SharedSpendResponse response;
}

final class _FinishFailed extends _FinishOutcome {
  const _FinishFailed(this.failure, this.stackTrace);

  final Object failure;
  final StackTrace stackTrace;
}

final class _FinishClosing extends _FinishOutcome {
  const _FinishClosing();
}

/// Presents a native-owned shared spend without retaining QR frame payloads.
///
/// Native code owns the scan, authorization and response bytes. This
/// controller accepts only typed events for the exact current operation and
/// exposes the immutable review and response descriptors needed by the UI.
final class SharedRequestController extends ChangeNotifier {
  SharedRequestController(
    this._service, {
    required Future<void> Function() waitForHiddenFrame,
    CameraService? camera,
    Duration Function()? now,
    SpendNetwork? expectedNetwork,
  }) : _hiddenFrame = waitForHiddenFrame,
       _camera = camera ?? PlatformCameraService(),
       _now = now ?? _sharedRequestClock(),
       _expectedNetwork =
           expectedNetwork ??
           (kSignerNetwork == 'mainnet'
               ? SpendNetwork.mainnet
               : SpendNetwork.testnet) {
    _events = _service.events.listen(_acceptEvent, onError: _acceptEventError);
  }

  static const expiredMessage =
      'Request expired. Scan it again to start a new review.';
  static const cleanupMessage =
      'Vizor Vault could not finish closing this step. Close and reopen the app.';
  static const walletAccessMessage =
      'Could not open your wallet on this phone. Review recovery steps before trying again.';
  static const wrongNetworkMessage =
      'This request uses a different network. Check the network in Vizor, then scan a matching request.';
  static const resourceLimitMessage =
      'This request exceeds the supported limits. Return to Vizor to prepare a new request.';
  static const unconfirmedResponseMessage =
      'Check Vizor before signing this transaction again.';

  final SharedSpendService _service;
  final CameraService _camera;
  final Future<void> Function() _hiddenFrame;
  final Duration Function() _now;
  final SpendNetwork _expectedNetwork;
  late final StreamSubscription<SharedSpendEvent> _events;

  _SharedRequestOperation? _operation;
  Timer? _expiryTimer;
  Timer? _countdownTimer;
  Completer<void>? _resume;
  SharedSpendReviewReady? _review;
  SharedSpendResponse? _response;
  SharedResponseFrameSource? _responseSource;
  Duration? _deadline;
  int _generation = 0;
  int _budgetGeneration = 0;
  bool _active = true;
  bool _disposed = false;
  bool _cleanupFault = false;
  bool _hasUnconfirmedResponse = false;
  CustodyFault? _custodyFault;

  RequestPhase phase = RequestPhase.idle;
  String? message;
  int uniqueFragments = 0;
  int expectedFragments = 0;

  bool get hasOwner => _operation != null;
  bool get hasCleanupFault => _cleanupFault;
  bool get hasUnconfirmedResponse => _hasUnconfirmedResponse;
  CustodyFault? get custodyFault => _custodyFault;
  bool get covered => !_active;
  bool get busy =>
      !_active ||
      const {
        RequestPhase.permission,
        RequestPhase.authenticating,
        RequestPhase.authorizing,
        RequestPhase.closing,
      }.contains(phase);
  bool get canStart =>
      !_disposed &&
      _active &&
      !_cleanupFault &&
      _custodyFault == null &&
      phase == RequestPhase.idle &&
      !hasOwner;
  bool get canApprove =>
      !_disposed &&
      _active &&
      !_cleanupFault &&
      _custodyFault == null &&
      phase == RequestPhase.reviewing &&
      _review != null &&
      hasOwner;

  String? get operationId => _operation?.id;
  bool get awaitingReview =>
      phase == RequestPhase.authenticating && _operation?.session != null;
  String? get scanHandle =>
      phase == RequestPhase.scanning ? _operation?.session?.handle : null;
  SharedSpendReviewReady? get review => _review;
  SharedSpendResponse? get response => _response;
  SharedResponseFrameSource? get responseSource => _responseSource;

  /// Remaining time in the current native-granted phase.
  int get remainingMs {
    final deadline = _deadline;
    if (deadline == null) return 0;
    final remaining = deadline - _now();
    return remaining.isNegative ? 0 : remaining.inMilliseconds;
  }

  Duration get remaining => Duration(milliseconds: remainingMs);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  Future<void> start() async {
    if (!canStart) return;
    final generation = ++_generation;
    _hasUnconfirmedResponse = false;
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
        message =
            'Camera permission is required. Allow it in settings and retry.';
        _notify();
        return;
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        phase = RequestPhase.idle;
        message = 'Camera access is unavailable. Return to this app and retry.';
        _notify();
      }
      return;
    }

    final current = _SharedRequestOperation(newPrivateOperationId());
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
      if (session.id != current.id) {
        throw const NativeFailure('invalid_shared_spend_session');
      }
      current.session = session;
      phase = RequestPhase.scanning;
      _setPhaseBudget(session.remainingMs);
      _notify();
    } catch (failure) {
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current)) {
        _recordFailure(failure);
        await close(message: _failureMessage(failure));
      }
    }
  }

  void _acceptEvent(SharedSpendEvent event) {
    final current = _operation;
    if (_disposed || current == null || event.id != current.id) return;
    if (current.cleanup != null) return;

    if (event is SharedSpendError) {
      final signing = phase == RequestPhase.authorizing;
      _recordFailure(event.failure);
      unawaited(
        close(message: _failureMessage(event.failure, signing: signing)),
      );
      return;
    }
    if (event is SharedSpendRevoked) {
      if (phase == RequestPhase.authenticating ||
          phase == RequestPhase.authorizing) {
        current.awaitingNativeFailure = true;
      }
      unawaited(
        close(message: 'Request closed. Start a new scan when you are ready.'),
      );
      return;
    }

    if (!_active) {
      // Only an OS authentication handoff may be temporarily inactive. Native
      // remains authoritative; the typed result is applied after resume.
      if (phase == RequestPhase.authenticating &&
          event is SharedSpendReviewReady) {
        unawaited(_applyReviewAfterResume(current, event));
        return;
      }
      unawaited(close());
      return;
    }

    switch (event) {
      case SharedSpendScanProgress():
        _acceptProgress(current, event);
      case SharedSpendScanReady():
        unawaited(_acceptScanReady(current, event));
      case SharedSpendReviewReady():
        _acceptReview(current, event);
      case SharedSpendRevoked():
      case SharedSpendError():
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
    _tightenPhaseBudget(event.remainingMs);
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
    phase = RequestPhase.authenticating;
    // Native scanReady is a transition from scan phase 1 to the hidden-review
    // handoff phase 3, so its remaining time is a fresh native grant.
    _setPhaseBudget(event.remainingMs);
    _notify();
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
          current.cleanup != null ||
          !_active ||
          phase != RequestPhase.authenticating) {
        return;
      }
      // Both platform implementations may emit the review synchronously from
      // inside this method before its Future reply reaches Dart.
      current.scanHiddenAcknowledgementStarted = true;
      await _service.acknowledgeScanHidden(current.id);
    } catch (failure) {
      if (current.cleanup == null && identical(_operation, current)) {
        _recordFailure(failure);
        await close(message: _failureMessage(failure));
      }
    }
  }

  Future<void> _applyReviewAfterResume(
    _SharedRequestOperation current,
    SharedSpendReviewReady event,
  ) async {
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
    _acceptReview(current, event);
  }

  void _acceptReview(
    _SharedRequestOperation current,
    SharedSpendReviewReady event,
  ) {
    if (phase != RequestPhase.authenticating ||
        !current.scanHiddenAcknowledgementStarted ||
        current.session?.handle != event.binding.handle ||
        event.review.review.network != _expectedNetwork) {
      unawaited(
        close(
          message: event.review.review.network != _expectedNetwork
              ? wrongNetworkMessage
              : 'The request could not be verified. Scan it again.',
        ),
      );
      return;
    }
    _review = event;
    phase = RequestPhase.reviewing;
    _setPhaseBudget(event.remainingMs, visibleCountdown: true);
    _notify();
  }

  Future<void> _rejectCurrentEvent() =>
      close(message: 'The request could not be verified. Scan it again.');

  Future<void> approve() async {
    final current = _operation;
    final frozen = _review;
    if (!canApprove || current == null || frozen == null) return;
    if (remainingMs == 0) {
      await close(message: expiredMessage);
      return;
    }

    phase = RequestPhase.authorizing;
    message = null;
    // The old review grant cannot be extrapolated into authorization. Native
    // bounds finish and supplies a fresh response grant on success.
    _clearBudget();
    _notify();

    try {
      final raw = _service.finish(current.id, frozen.binding);
      current.finishRpc = raw;
      unawaited(
        raw.then<void>(
          (pending) {
            if (_disposed || !identical(_operation, current)) return;
            current.finishResult = pending;
            current.displayId = pending.displayId;
            if (current.cleanup != null) _hasUnconfirmedResponse = true;
          },
          onError: (Object failure, StackTrace stackTrace) {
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
        _hasUnconfirmedResponse = true;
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
        _hasUnconfirmedResponse = true;
        return;
      }
      if (!identical(_review, frozen) || pending.id != current.id) {
        throw const NativeFailure('invalid_shared_spend_response');
      }
      _response = pending;
      _responseSource = SharedResponseFrameSource(
        service: _service,
        response: pending,
      );
      phase = RequestPhase.responded;
      _setPhaseBudget(pending.remainingMs, visibleCountdown: true);
      _notify();
    } catch (failure) {
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current)) {
        _recordFailure(failure);
        await close(message: _failureMessage(failure, signing: true));
      }
    }
  }

  Future<void> close({String? message}) {
    final current = _operation;
    if (current?.cleanup case final pending?) return pending;
    if (phase == RequestPhase.responded ||
        _response != null ||
        current?.finishResult != null) {
      _hasUnconfirmedResponse = true;
    }
    if (current != null || phase == RequestPhase.permission) ++_generation;
    _wake();
    _clearBudget();
    _review = null;
    _response = null;
    _responseSource?.close();
    _responseSource = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    this.message = _hasUnconfirmedResponse
        ? unconfirmedResponseMessage
        : message;

    if (current == null) {
      phase = _cleanupFault || _custodyFault != null
          ? RequestPhase.blocked
          : RequestPhase.idle;
      _notify();
      return Future<void>.value();
    }

    final done = Completer<void>();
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
    try {
      await _service.cancel(current.id);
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
    if (current.finishResult != null) _hasUnconfirmedResponse = true;

    try {
      await _service.acknowledgeHidden(
        current.id,
        displayId: current.displayId,
      );
    } catch (_) {
      failed = true;
    }
    if (failed) _cleanupFault = true;
    if (identical(_operation, current)) _operation = null;
    _custodyFault ??= current.terminalFault;
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    if (_cleanupFault) {
      message = cleanupMessage;
    } else if (_hasUnconfirmedResponse) {
      message = unconfirmedResponseMessage;
    } else if (_custodyFault != null) {
      message = walletAccessMessage;
    }
    _notify();
    done.complete();
  }

  void _recordFailure(Object failure) {
    if (failure is CustodyFault) _custodyFault ??= failure;
    if (failure is NativeFailure && failure.code == 'storage') {
      _cleanupFault = true;
    }
  }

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
    _custodyFault ??= current.terminalFault;
    if (failure is NativeFailure &&
        failure is! CustodyFault &&
        failure.code == 'storage') {
      _cleanupFault = true;
    }
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    message = _cleanupFault
        ? cleanupMessage
        : _custodyFault != null
        ? walletAccessMessage
        : 'Request closed. Start a new scan when you are ready.';
    _notify();
  }

  String _failureMessage(Object failure, {bool signing = false}) =>
      switch (failure) {
        NativeFailure(code: 'expired') => expiredMessage,
        NativeFailure(code: 'denied' || 'cancelled') =>
          signing ? 'Signing stopped. Scan a new request when you are ready.' : 'Authentication was cancelled. Start a new scan when you are ready.',
        NativeFailure(code: 'camera_permission') =>
          'Camera permission is required. Allow it in settings and retry.',
        NativeFailure(code: 'network_mismatch') => wrongNetworkMessage,
        NativeFailure(code: 'resource_limit') when !signing =>
          resourceLimitMessage,
        CustodyFault() => walletAccessMessage,
        _ =>
          signing
              ? 'Signed response unavailable. Check Vizor before signing again.'
              : 'The request could not be verified. Try scanning again.',
      };

  void _setPhaseBudget(int milliseconds, {bool visibleCountdown = false}) {
    _clearBudget();
    _deadline = _now() + Duration(milliseconds: milliseconds);
    _armBudget(milliseconds, visibleCountdown: visibleCountdown);
  }

  void _tightenPhaseBudget(int milliseconds) {
    final candidate = _now() + Duration(milliseconds: milliseconds);
    final deadline = _deadline;
    if (deadline == null || candidate < deadline) {
      _deadline = candidate;
      _armBudget(remainingMs);
    }
  }

  void _armBudget(int milliseconds, {bool visibleCountdown = false}) {
    _expiryTimer?.cancel();
    _countdownTimer?.cancel();
    final generation = ++_budgetGeneration;
    _expiryTimer = Timer(Duration(milliseconds: milliseconds), () {
      if (_disposed || generation != _budgetGeneration) return;
      final left = remainingMs;
      if (left > 0) {
        _armBudget(left, visibleCountdown: visibleCountdown);
        return;
      }
      unawaited(close(message: expiredMessage));
    });
    if (visibleCountdown) {
      late final Timer countdown;
      countdown = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_disposed ||
            generation != _budgetGeneration ||
            !const {
              RequestPhase.reviewing,
              RequestPhase.responded,
            }.contains(phase)) {
          countdown.cancel();
          if (identical(_countdownTimer, countdown)) {
            _countdownTimer = null;
          }
          return;
        }
        _notify();
      });
      _countdownTimer = countdown;
    }
  }

  void _clearBudget() {
    ++_budgetGeneration;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _deadline = null;
  }

  void invalidateRetiredFailures() {
    if (!hasOwner && !busy) ++_generation;
  }

  bool get canAcceptVerifiedRetirement =>
      !_disposed &&
      _active &&
      !hasOwner &&
      !busy &&
      !_cleanupFault &&
      const {RequestPhase.idle, RequestPhase.blocked}.contains(phase);

  void acceptVerifiedVaultRetirement() {
    if (!canAcceptVerifiedRetirement) {
      throw const NativeFailure('vault_storage');
    }
    ++_generation;
    _custodyFault = null;
    message = null;
    phase = RequestPhase.idle;
    _notify();
  }

  void onLifecycle(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _wake();
      if (_deadline != null && remainingMs == 0) {
        unawaited(close(message: expiredMessage));
        return;
      }
      _notify();
    } else if (!hasOwner &&
        (phase == RequestPhase.idle || phase == RequestPhase.blocked)) {
      _notify();
    } else if (state == AppLifecycleState.inactive &&
        (phase == RequestPhase.permission ||
            phase == RequestPhase.authenticating ||
            phase == RequestPhase.authorizing)) {
      _notify();
    } else {
      unawaited(close());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clearBudget();
    unawaited(_events.cancel());
    unawaited(close());
    super.dispose();
  }
}
