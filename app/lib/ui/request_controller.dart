import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/camera_service.dart';
import '../data/native_service.dart';
import '../data/custody_fault.dart';
import '../data/privacy_events.dart';
import '../data/review.dart';
import '../data/review_scan_service.dart';
import '../data/signing_response_display.dart';

enum RequestPhase {
  idle,
  permission,
  authenticating,
  scanning,
  reviewing,
  authorizing,
  responded,
  handoff,
  closing,
  blocked,
}

Duration Function() _requestClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

class _RequestOperation {
  _RequestOperation(this.id, this.deadline, this.profile);
  final String id;
  final Duration deadline;
  final ReviewScanProfile profile;
  ReviewScanSession? session;
  Future<void>? cleanup;
  int? cleanupGeneration;
  bool awaitingNativeFailure = false;
  CustodyFault? terminalFault;
}

/// Owns presentation, never account bytes, a seed or spending authorization.
/// Native custody independently owns the exact request and original deadline.
class RequestController extends ChangeNotifier {
  RequestController(
    this._service, {
    required Future<void> Function() waitForHiddenFrame,
    CameraService? camera,
    Duration Function()? now,
  }) : _hiddenFrame = waitForHiddenFrame,
       _camera = camera ?? PlatformCameraService(),
       _now = now ?? _requestClock() {
    _privacy = _service.privacyRevocations.listen((id) {
      if (_operation?.id == id) {
        if (phase == RequestPhase.authenticating ||
            phase == RequestPhase.authorizing) {
          _operation!.awaitingNativeFailure = true;
        }
        unawaited(
          close(
            message: 'Request closed. Start a new scan when you are ready.',
          ),
        );
      }
    });
  }

  final ReviewScanService _service;
  final CameraService _camera;
  final Future<void> Function() _hiddenFrame;
  final Duration Function() _now;
  late final StreamSubscription<String> _privacy;
  static const lifetime = Duration(seconds: 120);
  static const expiredMessage =
      'Request expired. Scan it again to start a new review.';
  static const cleanupMessage =
      'Private request cleanup could not be confirmed. Close and reopen the app before continuing.';
  static const wrongNetworkMessage =
      'This request uses a different network. Check the network in your wallet app, then scan a matching request.';

  /// Public, non-sensitive status that a route owner may carry to Home after
  /// hiding an unacknowledged signed response. No request or response content
  /// is retained with it.
  static const unconfirmedResponseMessage =
      'Signed response hidden. It may already be in your wallet app. Check before signing again.';
  _RequestOperation? _operation;
  Timer? _timeout;
  Completer<void>? _resume;
  int _generation = 0;
  bool _active = true;
  bool _disposed = false;
  bool _cleanupFault = false;
  bool _hasUnconfirmedResponse = false;
  CustodyFault? _custodyFault;
  RequestPhase phase = RequestPhase.idle;
  ReviewedOperation? review;
  SigningResponseDisplay? response;
  String? message;
  int uniqueFragments = 0;
  int expectedFragments = 0;
  ReviewScanProfile selectedProfile = ReviewScanProfile.ordinary;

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
  String? get operationId => _operation?.id;
  ReviewScanProfile? get operationProfile => _operation?.profile;
  bool get canApprove =>
      !_disposed &&
      _active &&
      !_cleanupFault &&
      _custodyFault == null &&
      phase == RequestPhase.reviewing &&
      review != null &&
      hasOwner;
  String? get scanHandle =>
      phase == RequestPhase.scanning ? _operation?.session?.handle : null;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  void selectProfile(ReviewScanProfile profile) {
    if (!canStart || !profile.supportedInBuild || selectedProfile == profile) {
      return;
    }
    selectedProfile = profile;
    if (!hasUnconfirmedResponse) message = null;
    _notify();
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
    final current = _RequestOperation(
      newPrivateOperationId(),
      _now() + lifetime,
      selectedProfile,
    );
    _operation = current;
    phase = RequestPhase.authenticating;
    _timeout = Timer(lifetime, () => unawaited(close(message: expiredMessage)));
    _notify();
    try {
      final session = await _service.start(current.id, current.profile);
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null) {
        // Native cleanup ACK already drains the originating start. Its late
        // reply cannot create another owner or justify touching a replacement.
        await current.cleanup;
        return;
      }
      if (_now() >= current.deadline) {
        await close(message: expiredMessage);
        return;
      }
      if (session.id != current.id || session.profile != current.profile) {
        throw const NativeFailure('invalid_scan_session');
      }
      current.session = session;
      phase = RequestPhase.scanning;
      _notify();
    } catch (failure) {
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current) && current.cleanup == null) {
        if (failure is CustodyFault) _custodyFault ??= failure;
        if (failure is NativeFailure && failure.code == 'vault_storage') {
          _cleanupFault = true;
        }
        await close(
          message: switch (failure) {
            NativeFailure(code: 'vault_expired') => expiredMessage,
            NativeFailure(code: 'vault_denied' || 'vault_cancelled') => 'Authentication was cancelled. Start a new scan when you are ready.',
            CustodyFault() => 'Protected vault access failed. Review recovery steps before another protected action.',
            _ => 'The request could not be opened. Keep your recovery backup and retry while active.',
          },
        );
      }
    }
  }

  void acceptCameraResult(
    String id,
    String handle,
    Map<String, dynamic> result,
  ) {
    final current = _operation;
    if (_disposed ||
        !_active ||
        phase != RequestPhase.scanning ||
        current?.id != id ||
        current?.session?.handle != handle) {
      return;
    }
    if (_now() >= current!.deadline) {
      unawaited(close(message: expiredMessage));
      return;
    }
    if (result['ok'] == false && result['error'] == 'wrong_network') {
      unawaited(close(message: wrongNetworkMessage));
      return;
    }
    try {
      if (result['ok'] != true || result['handle'] != handle) {
        throw const NativeFailure('invalid_camera_result');
      }
      if (result.containsKey('review')) {
        final completed = reviewedOperationFromNative(result);
        final matchesProfile = switch (current.profile) {
          ReviewScanProfile.ordinary =>
            completed is TransactionReview && !completed.isMultipleRecipient,
          ReviewScanProfile.multipleRecipientV1 =>
            completed is TransactionReview && completed.isMultipleRecipient,
          ReviewScanProfile.independentTransactionBatchV1 =>
            completed is IndependentBatchReview,
        };
        if (completed.handle != handle || !matchesProfile) {
          throw const NativeFailure('invalid_camera_result');
        }
        review = completed;
        phase = RequestPhase.reviewing;
      } else {
        final status = result['status'];
        final unique = result['uniqueFragments'];
        final expected = result['expectedFragments'];
        if ((status != 'incomplete' && status != 'duplicate') ||
            unique is! int ||
            unique < 1 ||
            unique > 256 ||
            expected is! int ||
            expected < 1 ||
            expected > 128 ||
            unique < uniqueFragments ||
            (expectedFragments != 0 && expectedFragments != expected)) {
          throw const NativeFailure('invalid_scan_progress');
        }
        uniqueFragments = unique;
        expectedFragments = expected;
      }
      _notify();
    } catch (_) {
      unawaited(
        close(
          message:
              'QR request rejected or camera unavailable. Start a new scan.',
        ),
      );
    }
  }

  Future<void> approve() async {
    final current = _operation;
    final frozen = review;
    if (!canApprove || current == null || frozen == null) return;
    if (_now() >= current.deadline) {
      await close(message: expiredMessage);
      return;
    }
    if (current.session?.handle != frozen.handle) {
      await close(message: 'Review changed. Scan the request again.');
      return;
    }
    phase = RequestPhase.authorizing;
    message = null;
    _notify();
    SigningResponseDisplay? pending;
    try {
      pending = await _service.approve(current.id, frozen);
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null) {
        pending.close();
        await current.cleanup;
        return;
      }
      if (_now() >= current.deadline) {
        pending.close();
        await close(message: expiredMessage);
        return;
      }
      if (!identical(review, frozen) || pending.isClosed) {
        throw const NativeFailure('invalid_response_display');
      }
      response = pending;
      pending = null;
      phase = RequestPhase.responded;
      _notify();
    } catch (failure) {
      pending?.close();
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current) && current.cleanup == null) {
        if (failure is CustodyFault) _custodyFault ??= failure;
        if (failure is NativeFailure && failure.code == 'vault_storage') {
          _cleanupFault = true;
        }
        await close(
          message: switch (failure) {
            NativeFailure(code: 'vault_expired') => expiredMessage,
            NativeFailure(code: 'vault_denied' || 'vault_cancelled') =>
              'Signing stopped. Scan a new request when you are ready.',
            CustodyFault() => 'Protected vault access failed. Review recovery steps before another protected action.',
            _ => 'Signed response unavailable. Check your wallet app before starting a new request.',
          },
        );
      }
    }
  }

  Future<void> acknowledgeResponse() async {
    if (_disposed ||
        !_active ||
        phase != RequestPhase.responded ||
        response == null) {
      return;
    }
    final cleanup = _close(responseAcknowledged: true);
    final generation = _generation;
    await cleanup;
    if (!_disposed &&
        _active &&
        !_cleanupFault &&
        generation == _generation &&
        _operation == null &&
        phase == RequestPhase.idle) {
      phase = RequestPhase.handoff;
      _notify();
    }
  }

  Future<void> close({String? message}) => _close(message: message);

  Future<void> _close({String? message, bool responseAcknowledged = false}) {
    final current = _operation;
    if (current?.cleanup case final pending?) return pending;
    final unconfirmedResponse =
        !responseAcknowledged &&
        (phase == RequestPhase.responded || response != null);
    if (unconfirmedResponse) {
      _hasUnconfirmedResponse = true;
    } else if (responseAcknowledged) {
      _hasUnconfirmedResponse = false;
    }
    if (current != null || phase == RequestPhase.permission) ++_generation;
    _wake();
    _timeout?.cancel();
    _timeout = null;
    review = null;
    response?.close();
    response = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    this.message = unconfirmedResponse ? unconfirmedResponseMessage : message;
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
    phase = RequestPhase.closing;
    // Hide before native revoke can reenter through the synchronous event stream.
    _notify();
    unawaited(Future<void>.microtask(() => _cleanup(current, done)));
    return done.future;
  }

  Future<void> _cleanup(_RequestOperation current, Completer<void> done) async {
    try {
      // Cancel can interrupt authentication; never queue it behind start's reply.
      await _service.cancel(current.id);
      await _hiddenFrame();
      await _service.acknowledgeHidden(current.id);
    } catch (_) {
      _cleanupFault = true;
    }
    if (identical(_operation, current)) _operation = null;
    _custodyFault ??= current.terminalFault;
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    if (_cleanupFault) message = cleanupMessage;
    _notify();
    done.complete();
  }

  Future<void> _lateFailure(_RequestOperation current, Object failure) async {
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
    if (failure is NativeFailure && failure.code == 'vault_storage') {
      _cleanupFault = true;
    }
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    message = _cleanupFault
        ? cleanupMessage
        : _custodyFault != null
        ? 'Protected vault access failed. Review recovery steps before another protected action.'
        : 'Authentication was cancelled. Start a new scan when you are ready.';
    _notify();
  }

  // A different protected route may start only after exact cleanup. Its new
  // generation must not inherit an old method reply that arrived after its ACK.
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

  /// Called only after the app verifies an exact removal receipt and a new
  /// empty inventory. Cleanup uncertainty is deliberately not resettable.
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
      if (_operation case final current?) {
        if (_now() >= current.deadline) {
          unawaited(close(message: expiredMessage));
          return;
        }
      }
      _notify();
    } else if (state == AppLifecycleState.inactive &&
        (phase == RequestPhase.permission ||
            phase == RequestPhase.authenticating ||
            phase == RequestPhase.authorizing)) {
      // Only native custody decides whether an authentication handoff survives.
      // Pending data stays hidden; true background always revokes this intent.
      _notify();
    } else {
      unawaited(close());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_privacy.cancel());
    unawaited(close());
    super.dispose();
  }
}
