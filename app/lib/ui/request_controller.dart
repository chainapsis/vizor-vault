import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/camera_service.dart';
import '../data/native_service.dart';
import '../data/qr_lifetime.dart';
import '../data/custody_fault.dart';
import '../data/privacy_events.dart';
import '../data/review.dart';
import '../data/review_scan_service.dart';
import '../data/signing_response_display.dart';
import 'copy/controller_messages.dart';

enum RequestPhase {
  idle,
  permission,
  authenticating,
  scanning,
  verifying,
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
  _RequestOperation(this.id, this.openedAt, this.profile);
  final String id;
  final Duration openedAt;
  QrLifetime? lifetime;
  Duration? deadline;
  bool expired(Duration now) =>
      lifetime is TimedQrLifetime && deadline != null && now >= deadline!;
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
        unawaited(close(message: requestClosedMessage));
      }
    });
  }

  final ReviewScanService _service;
  final CameraService _camera;
  final Future<void> Function() _hiddenFrame;
  final Duration Function() _now;
  late final StreamSubscription<String> _privacy;
  static const lifetime = Duration(seconds: 120);
  static const requestClosedMessage = ControllerMessage(
    ControllerMessageCode.requestClosed,
  );
  static const expiredMessage = ControllerMessage(
    ControllerMessageCode.requestExpired,
  );
  static const cleanupMessage = ControllerMessage(
    ControllerMessageCode.requestCleanupUnconfirmed,
  );
  _RequestOperation? _operation;
  Timer? _timeout;
  Completer<void>? _resume;
  int _generation = 0;
  bool _active = true;
  bool _disposed = false;
  bool _cleanupFault = false;
  CustodyFault? _custodyFault;
  RequestPhase phase = RequestPhase.idle;
  ReviewedOperation? review;
  SigningResponseDisplay? response;
  ControllerMessage? message;
  int uniqueFragments = 0;
  int expectedFragments = 0;
  ReviewScanProfile selectedProfile = ReviewScanProfile.ordinary;

  bool get hasOwner => _operation != null;
  bool get hasCleanupFault => _cleanupFault;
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
    if (!canStart || selectedProfile == profile) {
      return;
    }
    selectedProfile = profile;
    message = null;
    _notify();
  }

  Future<void> start() async {
    if (!canStart) return;
    final generation = ++_generation;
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
    final current = _RequestOperation(
      newPrivateOperationId(),
      _now(),
      selectedProfile,
    );
    _operation = current;
    phase = RequestPhase.authenticating;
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
      if (current.expired(_now())) {
        await close(message: expiredMessage);
        return;
      }
      if (session.id != current.id || session.profile != current.profile) {
        throw const NativeFailure('invalid_scan_session');
      }
      current.lifetime = session.lifetime;
      if (session.lifetime case TimedQrLifetime(:final remaining)) {
        final candidate = _now() + remaining;
        final original = current.openedAt + lifetime;
        current.deadline = candidate < original ? candidate : original;
        if (current.expired(_now())) {
          await close(message: expiredMessage);
          return;
        }
        _timeout = Timer(
          current.deadline! - _now(),
          () => unawaited(close(message: expiredMessage)),
        );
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
            NativeFailure(code: 'vault_denied' || 'vault_cancelled') =>
              const ControllerMessage(
                ControllerMessageCode.authenticationCancelled,
              ),
            CustodyFault() => const ControllerMessage(
              ControllerMessageCode.protectedVaultAccessFailed,
            ),
            _ => const ControllerMessage(
              ControllerMessageCode.requestOpenFailed,
            ),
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
    if (current!.expired(_now())) {
      unawaited(close(message: expiredMessage));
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
          message: const ControllerMessage(
            ControllerMessageCode.qrRequestRejected,
          ),
        ),
      );
    }
  }

  Future<void> approve() async {
    final current = _operation;
    final frozen = review;
    if (!canApprove || current == null || frozen == null) return;
    if (current.expired(_now())) {
      await close(message: expiredMessage);
      return;
    }
    if (current.session?.handle != frozen.handle) {
      await close(
        message: const ControllerMessage(ControllerMessageCode.reviewChanged),
      );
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
      if (current.expired(_now())) {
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
              const ControllerMessage(ControllerMessageCode.signingStopped),
            CustodyFault() => const ControllerMessage(
              ControllerMessageCode.protectedVaultAccessFailed,
            ),
            _ => const ControllerMessage(
              ControllerMessageCode.signedResponseUnavailableForNewRequest,
            ),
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
    final cleanup = close();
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

  Future<void> close({ControllerMessage? message}) {
    final current = _operation;
    if (current?.cleanup case final pending?) return pending;
    if (current != null || phase == RequestPhase.permission) ++_generation;
    _wake();
    _timeout?.cancel();
    _timeout = null;
    review = null;
    response?.close();
    response = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    this.message = message;
    if (current == null) {
      phase =
          _cleanupFault || _custodyFault != null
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
    phase =
        _cleanupFault || _custodyFault != null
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
    phase =
        _cleanupFault || _custodyFault != null
            ? RequestPhase.blocked
            : RequestPhase.idle;
    message =
        _cleanupFault
            ? cleanupMessage
            : _custodyFault != null
            ? const ControllerMessage(
              ControllerMessageCode.protectedVaultAccessFailed,
            )
            : const ControllerMessage(
              ControllerMessageCode.authenticationCancelled,
            );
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
        if (current.expired(_now())) {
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
