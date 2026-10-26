import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/camera_service.dart';
import '../data/native_service.dart';
import '../data/privacy_events.dart';
import '../data/qr_lifetime.dart';
import '../data/unified_scan_service.dart';
import 'copy/controller_messages.dart';
import 'private_operation.dart';

enum UnifiedScanPhase {
  idle,
  permission,
  starting,
  scanning,
  candidate,
  adopting,
  closing,
  blocked,
}

final class UnifiedScanFailureNotice {
  const UnifiedScanFailureNotice({
    required this.message,
    required this.supportCode,
  });

  final ControllerMessage message;
  final String supportCode;
}

abstract interface class PreparedUnifiedSelection {
  String get selectedHandle;
  void commit(QrLifetime maximumLifetime);
  Future<PrivateCloseOutcome> cleanup();
}

typedef UnifiedSelectionPreparer =
    PreparedUnifiedSelection Function(UnifiedScanSelection selection);

final class _UnifiedOperation {
  _UnifiedOperation(this.id);

  final String id;
  Future<UnifiedScanSession>? start;
  UnifiedScanSession? session;
  QrLifetime? lifetime;
  Duration? deadline;
  PreparedUnifiedSelection? prepared;
  Future<void>? cleanup;
}

Duration Function() _unifiedClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

final class UnifiedScanController extends ChangeNotifier {
  UnifiedScanController(
    this._service, {
    required this.prepareSelection,
    required Future<void> Function() waitForHiddenFrame,
    CameraService? camera,
    Duration Function()? now,
  }) : _hiddenFrame = waitForHiddenFrame,
       _camera = camera ?? PlatformCameraService(),
       _now = now ?? _unifiedClock() {
    _events = _service.events.listen(_acceptEvent, onError: _acceptEventError);
    _privacy = _service.privacyRevocations.listen((id) {
      if (_operation?.id == id) unawaited(close());
    });
  }

  static const guidance = ControllerMessage(
    ControllerMessageCode.unifiedScanGuidance,
  );
  static const unsupportedMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanUnsupported,
  );
  static const cleanupMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanCleanupUnconfirmed,
  );
  static const expiredMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanExpired,
  );
  static const networkMismatchMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanNetworkMismatch,
  );
  static const failureMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanFailed,
  );
  static const cameraUnavailableMessage = ControllerMessage(
    ControllerMessageCode.cameraAccessRetry,
  );
  static const cameraResourceLimitMessage = ControllerMessage(
    ControllerMessageCode.cameraResourceBusy,
  );
  static const invalidCameraResultMessage = ControllerMessage(
    ControllerMessageCode.cameraResultUnreadable,
  );

  static const _genericSupportCode = 'unified_scan_unavailable';
  static const _nativeCameraResultCodes = {
    'camera_inactive',
    'camera_invalid_frame',
    'camera_invalid_handle',
    'camera_native',
    'camera_permission',
    'camera_resource_limit',
    'camera_unavailable',
  };
  static const _wrapperCameraResultCodes = {
    'camera_start_failed',
    'camera_result_invalid',
  };
  static const _admittedSupportCodes = {
    'inactive',
    'busy',
    'cancelled',
    'expired',
    'denied',
    'unavailable',
    'camera_permission',
    'network_mismatch',
    'resource_limit',
    'storage',
    'native',
  };
  static const _localSupportCodes = {
    _genericSupportCode,
    ..._nativeCameraResultCodes,
    'invalid_camera_result',
    'invalid_unified_scan_event',
    'invalid_unified_scan_lifetime',
    'invalid_unified_scan_progress',
    'invalid_unified_scan_reply',
    'invalid_unified_scan_selection',
    'invalid_unified_scan_session',
  };

  final UnifiedScanService _service;
  final UnifiedSelectionPreparer prepareSelection;
  final Future<void> Function() _hiddenFrame;
  final CameraService _camera;
  final Duration Function() _now;
  late final StreamSubscription<UnifiedScanEvent> _events;
  late final StreamSubscription<String> _privacy;

  _UnifiedOperation? _operation;
  Timer? _timeout;
  Completer<void>? _resume;
  int _generation = 0;
  bool _active = true;
  bool _disposed = false;
  bool _cleanupFault = false;
  PrivateCloseOutcome? _settledOutcome;
  UnifiedScanFailureNotice? _terminalFailure;
  UnifiedScanEvent? _inactiveEvent;
  bool _inactiveCandidateObserved = false;

  UnifiedScanPhase phase = UnifiedScanPhase.idle;
  ControllerMessage? message;

  bool get covered => !_active;
  bool get hasOwner => _operation != null;
  bool get hasCleanupFault => _cleanupFault;
  PrivateCloseOutcome? get settledOutcome => _settledOutcome;
  UnifiedScanFailureNotice? get terminalFailure => _terminalFailure;
  String? get operationId => _operation?.id;
  String? get scanHandle =>
      phase == UnifiedScanPhase.scanning ? _operation?.session?.handle : null;
  bool get busy =>
      !_active ||
      const {
        UnifiedScanPhase.permission,
        UnifiedScanPhase.starting,
        UnifiedScanPhase.candidate,
        UnifiedScanPhase.adopting,
        UnifiedScanPhase.closing,
      }.contains(phase);
  bool get canStart =>
      !_disposed &&
      _active &&
      !_cleanupFault &&
      phase == UnifiedScanPhase.idle &&
      _operation == null;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  bool _current(_UnifiedOperation operation, int generation) =>
      !_disposed &&
      identical(_operation, operation) &&
      _generation == generation &&
      operation.cleanup == null;

  Future<void> start() async {
    if (!canStart) return;
    _settledOutcome = null;
    _terminalFailure = null;
    _inactiveEvent = null;
    _inactiveCandidateObserved = false;
    final generation = ++_generation;
    phase = UnifiedScanPhase.permission;
    message = null;
    _notify();
    try {
      final allowed = await _camera.requestPermission();
      while (!_disposed && generation == _generation && !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed || generation != _generation) return;
      if (!allowed) {
        phase = UnifiedScanPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraPermissionRequired,
        );
        _notify();
        return;
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        phase = UnifiedScanPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraAccessReturnAndRetry,
        );
        _notify();
      }
      return;
    }

    final current = _UnifiedOperation(newPrivateOperationId());
    _operation = current;
    phase = UnifiedScanPhase.starting;
    _notify();
    final pending = _service.start(current.id);
    current.start = pending;
    try {
      final session = await pending;
      if (!_current(current, generation)) return;
      if (session.id != current.id) {
        throw const NativeFailure('invalid_unified_scan_session');
      }
      current.session = session;
      _observeLifetime(current, session.lifetime);
      if (_expired(current)) {
        await _closeForFailure(current, const NativeFailure('expired'));
        return;
      }
      phase = UnifiedScanPhase.scanning;
      _notify();
    } catch (failure) {
      if (_current(current, generation)) {
        await _closeForFailure(current, failure);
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
        phase != UnifiedScanPhase.scanning ||
        current?.id != id ||
        current?.session?.handle != handle) {
      return;
    }
    final error = result['error'];
    if (result.length == 2 &&
        result['ok'] == false &&
        error is String &&
        (_nativeCameraResultCodes.contains(error) ||
            _wrapperCameraResultCodes.contains(error))) {
      final supportCode = switch (error) {
        'camera_start_failed' => 'camera_unavailable',
        'camera_result_invalid' => 'invalid_camera_result',
        _ => error,
      };
      unawaited(
        _closeForFailure(
          current!,
          NativeFailure(supportCode),
          message: switch (error) {
            'camera_resource_limit' => cameraResourceLimitMessage,
            'camera_start_failed' ||
            'camera_result_invalid' => cameraUnavailableMessage,
            _ => invalidCameraResultMessage,
          },
        ),
      );
      return;
    }
    unawaited(
      _closeForFailure(
        current!,
        const NativeFailure('invalid_camera_result'),
        message: invalidCameraResultMessage,
      ),
    );
  }

  void _acceptEvent(UnifiedScanEvent event) {
    final current = _operation;
    final session = current?.session;
    if (_disposed ||
        current == null ||
        session == null ||
        current.cleanup != null ||
        event.id != current.id ||
        event.handle != session.handle ||
        event.generation != session.generation) {
      return;
    }
    if (!_active) {
      _retainInactiveEvent(event, current);
      return;
    }
    _processEvent(event, current);
  }

  void _retainInactiveEvent(UnifiedScanEvent event, _UnifiedOperation current) {
    if (event is UnifiedScanError || event is UnifiedScanInvalid) {
      _inactiveEvent = event;
      _inactiveCandidateObserved = false;
    } else if (event is UnifiedScanCandidate &&
        (_inactiveEvent == null || _inactiveEvent is UnifiedScanUnsupported)) {
      try {
        // Native remaining time is a receipt-time snapshot. Tighten the
        // absolute deadline now so inactive residence cannot renew it.
        _observeLifetime(current, event.lifetime);
      } catch (failure) {
        unawaited(_closeForFailure(current, failure));
        return;
      }
      _inactiveEvent = event;
      _inactiveCandidateObserved = true;
    } else if (event is UnifiedScanUnsupported &&
        (_inactiveEvent == null || _inactiveEvent is UnifiedScanUnsupported)) {
      _inactiveEvent = event;
      _inactiveCandidateObserved = false;
    }
  }

  void _processEvent(
    UnifiedScanEvent event,
    _UnifiedOperation current, {
    bool candidateLifetimeObserved = false,
  }) {
    switch (event) {
      case UnifiedScanUnsupported(:final code, :final detectedNetwork):
        if (phase != UnifiedScanPhase.scanning) return;
        final guidance = _guidanceMessage(code, detectedNetwork);
        if (message != guidance) {
          message = guidance;
          _notify();
        }
      case UnifiedScanCandidate(:final lifetime):
        if (phase != UnifiedScanPhase.scanning) return;
        if (!candidateLifetimeObserved) {
          try {
            _observeLifetime(current, lifetime);
          } catch (failure) {
            unawaited(_closeForFailure(current, failure));
            return;
          }
        }
        if (_expired(current)) {
          unawaited(_closeForFailure(current, const NativeFailure('expired')));
          return;
        }
        phase = UnifiedScanPhase.candidate;
        message = null;
        _notify();
        unawaited(_adopt(current, _generation));
      case UnifiedScanError(:final failure):
        unawaited(_closeForFailure(current, failure));
      case UnifiedScanInvalid():
        unawaited(
          _closeForFailure(
            current,
            const NativeFailure('invalid_unified_scan_event'),
            message: const ControllerMessage(
              ControllerMessageCode.unifiedScanUnsafeFailure,
            ),
          ),
        );
    }
  }

  static ControllerMessage _guidanceMessage(
    UnifiedScanGuidanceCode code,
    UnifiedScanDetectedNetwork? detected,
  ) => switch (code) {
    UnifiedScanGuidanceCode.unsupportedQr => unsupportedMessage,
    UnifiedScanGuidanceCode.addressMalformed => const ControllerMessage(
      ControllerMessageCode.addressMalformed,
    ),
    UnifiedScanGuidanceCode.addressTooLong => const ControllerMessage(
      ControllerMessageCode.addressTooLong,
    ),
    UnifiedScanGuidanceCode.addressTooLongWrongNetwork =>
      ControllerMessage.addressTooLongWrongNetwork(_networkLabel(detected)),
    UnifiedScanGuidanceCode.addressTooLongUnavailableNetwork =>
      const ControllerMessage(
        ControllerMessageCode.addressTooLongUnsupportedNetwork,
      ),
  };

  static ControllerNetworkLabel _networkLabel(
    UnifiedScanDetectedNetwork? network,
  ) => switch (network) {
    UnifiedScanDetectedNetwork.mainnet => ControllerNetworkLabel.mainnet,
    UnifiedScanDetectedNetwork.testnet => ControllerNetworkLabel.testnet,
    _ => ControllerNetworkLabel.unknown,
  };

  void _acceptEventError(Object failure, StackTrace stackTrace) {
    // A stream error has no identity and therefore has no authority to close
    // the current owner. Platform parsing projects attributable malformed
    // events as [UnifiedScanInvalid] instead.
  }

  Future<void> _adopt(_UnifiedOperation current, int generation) async {
    try {
      await _hiddenFrame();
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      final selection = await _service.acknowledgeHidden(
        current.session!,
        _remainingLifetime(current),
      );
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      final prepared = prepareSelection(selection);
      if (prepared.selectedHandle != selection.selectedHandle) {
        throw const NativeFailure('invalid_unified_scan_selection');
      }
      current.prepared = prepared;
      phase = UnifiedScanPhase.adopting;
      _notify();
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      await _service.acknowledgeSelection(current.session!, selection);
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      prepared.commit(_remainingLifetime(current));
      _timeout?.cancel();
      _timeout = null;
      if (identical(_operation, current)) _operation = null;
      phase = UnifiedScanPhase.idle;
      message = null;
      _notify();
    } catch (failure) {
      if (_current(current, generation)) {
        await _closeForFailure(current, failure);
      }
    }
  }

  Future<void> acknowledgeSelectedPresentation(
    UnifiedScanSelection selection,
  ) => _service.acknowledgePresentation(selection);

  Future<void> close() => _close();

  Future<void> _close({ControllerMessage? message}) {
    final current = _operation;
    if (current?.cleanup case final pending?) return pending;
    if (current != null || phase == UnifiedScanPhase.permission) ++_generation;
    _wake();
    _timeout?.cancel();
    _timeout = null;
    _inactiveEvent = null;
    _inactiveCandidateObserved = false;
    this.message = message;
    if (current == null) {
      _settledOutcome =
          _cleanupFault
              ? PrivateCloseOutcome.failed
              : PrivateCloseOutcome.released;
      phase = _cleanupFault ? UnifiedScanPhase.blocked : UnifiedScanPhase.idle;
      _notify();
      return Future<void>.value();
    }
    final done = Completer<void>();
    current.cleanup = done.future;
    phase = UnifiedScanPhase.closing;
    _notify();
    unawaited(Future<void>.microtask(() => _cleanup(current, done)));
    return done.future;
  }

  Future<PrivateCloseOutcome> closePresentation() async {
    await close();
    return _settledOutcome ?? PrivateCloseOutcome.failed;
  }

  Future<void> _cleanup(_UnifiedOperation current, Completer<void> done) async {
    var failed = false;
    final prepared = current.prepared;
    if (prepared != null) {
      try {
        failed = await prepared.cleanup() == PrivateCloseOutcome.failed;
      } catch (_) {
        failed = true;
      }
    } else {
      try {
        final session = current.session ?? await current.start;
        if (session != null) {
          current.session = session;
          await _service.cancel(session);
          await _hiddenFrame();
          await _service.acknowledgeCancelledHidden(session);
        }
      } catch (_) {
        failed = true;
      }
    }
    if (failed) _cleanupFault = true;
    if (identical(_operation, current)) _operation = null;
    phase = _cleanupFault ? UnifiedScanPhase.blocked : UnifiedScanPhase.idle;
    if (_cleanupFault) message = cleanupMessage;
    _settledOutcome =
        _cleanupFault
            ? PrivateCloseOutcome.failed
            : PrivateCloseOutcome.released;
    _notify();
    done.complete();
  }

  void _observeLifetime(_UnifiedOperation operation, QrLifetime lifetime) {
    final current = operation.lifetime;
    if (current != null &&
        (current is UntimedQrLifetime) != (lifetime is UntimedQrLifetime)) {
      throw const NativeFailure('invalid_unified_scan_lifetime');
    }
    if (current is TimedQrLifetime &&
        lifetime is TimedQrLifetime &&
        lifetime.remaining > current.remaining) {
      throw const NativeFailure('invalid_unified_scan_lifetime');
    }
    operation.lifetime = lifetime;
    if (lifetime case TimedQrLifetime(:final remaining)) {
      final candidate = _now() + remaining;
      final deadline = operation.deadline;
      operation.deadline =
          deadline == null || candidate < deadline ? candidate : deadline;
      _armDeadline(operation);
    }
  }

  void _armDeadline(_UnifiedOperation operation) {
    final deadline = operation.deadline;
    if (deadline == null) return;
    _timeout?.cancel();
    final remaining = deadline - _now();
    if (remaining <= Duration.zero) {
      scheduleMicrotask(
        () => unawaited(
          _closeForFailure(operation, const NativeFailure('expired')),
        ),
      );
      return;
    }
    _timeout = Timer(remaining, () {
      if (identical(_operation, operation)) {
        unawaited(_closeForFailure(operation, const NativeFailure('expired')));
      }
    });
  }

  bool _expired(_UnifiedOperation operation) => switch (operation.deadline) {
    final deadline? when _now() >= deadline => true,
    _ => false,
  };

  QrLifetime _remainingLifetime(_UnifiedOperation operation) {
    if (operation.lifetime is UntimedQrLifetime) {
      return const UntimedQrLifetime();
    }
    final deadline = operation.deadline;
    if (deadline == null) {
      throw const NativeFailure('invalid_unified_scan_lifetime');
    }
    final remaining = deadline - _now();
    if (remaining <= Duration.zero) {
      throw const NativeFailure('expired');
    }
    return TimedQrLifetime(remaining);
  }

  Future<void> _closeForFailure(
    _UnifiedOperation operation,
    Object failure, {
    String? supportCode,
    ControllerMessage? message,
  }) {
    if (_disposed ||
        !identical(_operation, operation) ||
        operation.cleanup != null) {
      return Future<void>.value();
    }
    final code = _normalizeSupportCode(supportCode ?? failure);
    final notice = UnifiedScanFailureNotice(
      message: message ?? _failureMessage(code),
      supportCode: code,
    );
    _terminalFailure = notice;
    return _close(message: notice.message);
  }

  String _normalizeSupportCode(Object failure) {
    final code = failure is NativeFailure ? failure.code : failure;
    return code is String &&
            (_admittedSupportCodes.contains(code) ||
                _localSupportCodes.contains(code))
        ? code
        : _genericSupportCode;
  }

  ControllerMessage _failureMessage(String code) => switch (code) {
    'expired' => expiredMessage,
    'camera_permission' => const ControllerMessage(
      ControllerMessageCode.cameraPermissionRequired,
    ),
    'network_mismatch' => networkMismatchMessage,
    'resource_limit' || 'busy' => const ControllerMessage(
      ControllerMessageCode.scannerResourceBusy,
    ),
    'inactive' ||
    'cancelled' => const ControllerMessage(ControllerMessageCode.scanStopped),
    'denied' => const ControllerMessage(ControllerMessageCode.scanNotApproved),
    'storage' => const ControllerMessage(
      ControllerMessageCode.scanStorageUnavailable,
    ),
    _ => failureMessage,
  };

  void clearTerminalFailure() => _terminalFailure = null;

  void onLifecycle(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _wake();
      if (_operation case final current? when _expired(current)) {
        unawaited(_closeForFailure(current, const NativeFailure('expired')));
        return;
      }
      final deferred = _inactiveEvent;
      final candidateLifetimeObserved = _inactiveCandidateObserved;
      _inactiveEvent = null;
      _inactiveCandidateObserved = false;
      if (deferred != null) {
        final current = _operation;
        if (current != null) {
          _processEvent(
            deferred,
            current,
            candidateLifetimeObserved: candidateLifetimeObserved,
          );
        }
      } else {
        _notify();
      }
    } else if (state == AppLifecycleState.inactive) {
      _notify();
    } else if (hasOwner || phase == UnifiedScanPhase.permission) {
      unawaited(close());
    } else {
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timeout?.cancel();
    unawaited(_events.cancel());
    unawaited(_privacy.cancel());
    unawaited(close());
    super.dispose();
  }
}
