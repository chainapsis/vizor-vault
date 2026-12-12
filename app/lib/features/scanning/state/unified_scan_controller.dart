import 'dart:async';

import 'package:flutter/widgets.dart';

import '../native/camera_permission_client.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/qr/qr_lifetime.dart';
import '../native/unified_scan_client.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/native/private_operation.dart';
import '../../signing/state/shared_request_controller.dart';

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
  bool get acceptsSelectedState;
  int get selectedStateEpoch;
  void preserveSelectedTerminalCause(SelectedScanSnapshot state);
  String? applySelectedState(SelectedScanSnapshot state);
  void commit(QrLifetime maximumLifetime);
  Future<PrivateCloseOutcome> cleanup({NativeFailure? failure});
}

typedef UnifiedSelectionPreparer = PreparedUnifiedSelection Function(
  UnifiedScanSelection selection,
);

final class _UnifiedOperation {
  _UnifiedOperation(this.id, this.purpose);

  final String id;
  final UnifiedScanPurpose purpose;
  Future<UnifiedScanSession>? start;
  UnifiedScanSession? session;
  QrLifetime? lifetime;
  Duration? deadline;
  PreparedUnifiedSelection? prepared;
  bool preparedCommitted = false;
  bool privacyStartedCleanup = false;
  NativeFailure? preparedCleanupFailure;
  Future<void>? cleanup;
}

final class _SelectedReconciliation {
  _SelectedReconciliation(this.selection, this.prepared, this.lastRevision);

  final UnifiedRequestSelection selection;
  final PreparedUnifiedSelection prepared;
  int lastRevision;
  Future<void>? inFlight;
  bool queued = false;
  bool closed = false;
  Timer? periodic;
}

final class _ApplicationSettingsReturn {
  _ApplicationSettingsReturn(this.generation);

  final int generation;
  bool leftForeground = false;
  bool requestCompleted = false;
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
    CameraPermissionClient? camera,
    Duration Function()? now,
  }) : _hiddenFrame = waitForHiddenFrame,
       _camera = camera ?? PlatformCameraPermissionClient(),
       _now = now ?? _unifiedClock() {
    _events = _service.events.listen(_acceptEvent, onError: _acceptEventError);
    _selectedHints = _service.selectedStateHints.listen(_acceptSelectedHint);
    _privacy = _service.privacyRevocations.listen((id) {
      final current = _operation;
      if (current?.id == id && current?.cleanup == null) {
        current!.privacyStartedCleanup = true;
        unawaited(close());
      }
    });
  }

  static const guidance = ControllerMessage(
    ControllerMessageCode.unifiedScanGuidance,
  );
  static const unsupportedMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanUnsupported,
  );
  static const paymentLinkMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanPaymentLink,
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
    'unsupported_address',
    'external_sapling_recipient',
    'orchard_inflow',
    'sapling_new_funds',
    'consensus_branch_expiry',
    'expiry_out_of_range',
    'unsupported_qr',
    'unsupported_request',
    'unsupported_version',
    'one_time_address_verification_disabled',
    'pq_transparent_signing_disabled',
    'round_continuation_unavailable',
    'storage',
    'native',
    'invalid_input',
    'binding_mismatch',
    'mixed_purpose',
    'signing_failed',
    'scan_purpose_request_not_allowed',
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

  final UnifiedScanClient _service;
  final UnifiedSelectionPreparer prepareSelection;
  final Future<void> Function() _hiddenFrame;
  final CameraPermissionClient _camera;
  final Duration Function() _now;
  late final StreamSubscription<UnifiedScanEvent> _events;
  late final StreamSubscription<SelectedScanStateHint> _selectedHints;
  late final StreamSubscription<String> _privacy;

  _UnifiedOperation? _operation;
  UnifiedScanPurpose _purpose = UnifiedScanPurpose.any;
  UnifiedScanPurpose get purpose => _purpose;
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
  _SelectedReconciliation? _selectedReconciliation;
  _ApplicationSettingsReturn? _applicationSettingsReturn;

  UnifiedScanPhase phase = UnifiedScanPhase.idle;
  ControllerMessage? message;

  bool get covered => !_active;
  bool get hasOwner => _operation != null;
  bool get hasCleanupFault => _cleanupFault;
  PrivateCloseOutcome? get settledOutcome => _settledOutcome;
  UnifiedScanFailureNotice? get terminalFailure => _terminalFailure;
  String? get operationId => _operation?.id;
  String? get scanHandle =>
      const {
        UnifiedScanPhase.scanning,
        UnifiedScanPhase.candidate,
        UnifiedScanPhase.adopting,
      }.contains(phase)
      ? _operation?.session?.handle
      : null;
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

  void reportApplicationSettingsFailure() {
    if (_disposed || phase != UnifiedScanPhase.idle || _operation != null) {
      return;
    }
    _applicationSettingsReturn = null;
    message = const ControllerMessage(
      ControllerMessageCode.applicationSettingsOpenFailed,
    );
    _notify();
  }

  Future<void> openApplicationSettings(Future<void> Function() open) async {
    if (_disposed ||
        !_active ||
        phase != UnifiedScanPhase.idle ||
        _operation != null ||
        message?.code != ControllerMessageCode.cameraPermissionRequired) {
      return;
    }
    final pending = _ApplicationSettingsReturn(_generation);
    _applicationSettingsReturn = pending;
    try {
      await open();
    } catch (_) {
      if (identical(_applicationSettingsReturn, pending)) {
        reportApplicationSettingsFailure();
      }
      return;
    }
    if (!identical(_applicationSettingsReturn, pending)) return;
    pending.requestCompleted = true;
    _retryAfterApplicationSettingsReturn(pending);
  }

  bool _settingsReturnIsCurrent(_ApplicationSettingsReturn pending) =>
      !_disposed &&
      pending.generation == _generation &&
      phase == UnifiedScanPhase.idle &&
      _operation == null &&
      message?.code == ControllerMessageCode.cameraPermissionRequired;

  void _retryAfterApplicationSettingsReturn(
    _ApplicationSettingsReturn pending,
  ) {
    if (!identical(_applicationSettingsReturn, pending) ||
        !pending.requestCompleted ||
        !pending.leftForeground ||
        !_active) {
      return;
    }
    if (!_settingsReturnIsCurrent(pending)) return;
    scheduleMicrotask(() {
      // Closing the scan can happen after resume, before this queued retry.
      // The exact settings intent must still own the public scan surface.
      if (!identical(_applicationSettingsReturn, pending) ||
          !_active ||
          !_settingsReturnIsCurrent(pending)) {
        return;
      }
      _applicationSettingsReturn = null;
      if (canStart) unawaited(start());
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  bool _matchesCurrent(_UnifiedOperation operation, int generation) =>
      !_disposed &&
      identical(_operation, operation) &&
      _generation == generation;

  bool _current(_UnifiedOperation operation, int generation) =>
      _matchesCurrent(operation, generation) && operation.cleanup == null;

  bool _acceptsTerminalFailure(_UnifiedOperation operation, int generation) =>
      _matchesCurrent(operation, generation) ||
      (!_disposed &&
          identical(_operation, operation) &&
          operation.privacyStartedCleanup &&
          operation.cleanup != null);

  Future<void> start({UnifiedScanPurpose? purpose}) async {
    if (!canStart) return;
    _applicationSettingsReturn = null;
    if (purpose != null) _purpose = purpose;
    final scanPurpose = _purpose;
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

    final current = _UnifiedOperation(newPrivateOperationId(), scanPurpose);
    _operation = current;
    phase = UnifiedScanPhase.starting;
    _notify();
    final pending = _service.start(current.id, purpose: current.purpose);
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
        event.id != current.id ||
        event.handle != session.handle ||
        event.generation != session.generation) {
      return;
    }
    if (current.cleanup != null) {
      if (current.privacyStartedCleanup && event is UnifiedScanError) {
        unawaited(_closeForFailure(current, event.failure));
      }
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
    UnifiedScanGuidanceCode.paymentLink => paymentLinkMessage,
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
      final selection = await _service.adopt(
        current.session!,
        _remainingLifetime(current),
      );
      // Keep the current result across transient inactivity; retirement and
      // expiry wake this wait and still fail the original admission checks.
      while (_current(current, generation) && !_active && !_expired(current)) {
        await (_resume ??= Completer<void>()).future;
      }
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      if (current.purpose == UnifiedScanPurpose.address &&
          selection is UnifiedRequestSelection) {
        throw const NativeFailure('scan_purpose_request_not_allowed');
      }
      final prepared = prepareSelection(selection);
      if (prepared.selectedHandle != selection.selectedHandle) {
        throw const NativeFailure('invalid_unified_scan_selection');
      }
      current.prepared = prepared;
      int? selectedRevision;
      if (selection case final UnifiedRequestSelection request) {
        final reconciled = await _reconcileSelectedRequest(
          request,
          prepared,
          isCurrent: () => _current(current, generation),
        );
        if (reconciled == null) return;
        selectedRevision = reconciled.revision;
      }
      phase = UnifiedScanPhase.adopting;
      _notify();
      // Keep the current result across transient inactivity; retirement and
      // expiry wake this wait and still fail the original admission checks.
      while (_current(current, generation) && !_active && !_expired(current)) {
        await (_resume ??= Completer<void>()).future;
      }
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      await _service.acknowledgeSelection(current.session!, selection);
      // Keep the current result across transient inactivity; retirement and
      // expiry wake this wait and still fail the original admission checks.
      while (_current(current, generation) && !_active && !_expired(current)) {
        await (_resume ??= Completer<void>()).future;
      }
      if (!_current(current, generation) || !_active || _expired(current)) {
        if (_current(current, generation) && _expired(current)) {
          await _closeForFailure(current, const NativeFailure('expired'));
        }
        return;
      }
      prepared.commit(_remainingLifetime(current));
      current.preparedCommitted = true;
      if (selection case final UnifiedRequestSelection request) {
        final selectedEpoch = prepared.selectedStateEpoch;
        final reconciled = await _reconcileSelectedRequest(
          request,
          prepared,
          isCurrent: () =>
              _current(current, generation) &&
              prepared.acceptsSelectedState &&
              prepared.selectedStateEpoch == selectedEpoch,
        );
        if (reconciled == null) {
          if (!_current(current, generation)) return;
          if (prepared.acceptsSelectedState) {
            _activateSelectedReconciliation(
              request,
              prepared,
              selectedRevision!,
            );
          }
        } else if (reconciled.phase == SelectedScanPhase.scanning) {
          _activateSelectedReconciliation(
            request,
            prepared,
            reconciled.revision,
          );
        }
      }
      _timeout?.cancel();
      _timeout = null;
      if (identical(_operation, current)) _operation = null;
      phase = UnifiedScanPhase.idle;
      message = null;
      _notify();
    } catch (failure) {
      if (_acceptsTerminalFailure(current, generation)) {
        await _closeForFailure(current, failure);
      }
    }
  }

  Future<({SelectedScanPhase phase, int revision})?> _reconcileSelectedRequest(
    UnifiedRequestSelection selection,
    PreparedUnifiedSelection prepared, {
    bool Function()? isCurrent,
  }) async {
    Future<T?> awaitCurrent<T>(Future<T> future) async {
      try {
        final value = await future;
        if (isCurrent != null && !isCurrent()) return null;
        return value;
      } catch (_) {
        if (isCurrent != null && !isCurrent()) return null;
        rethrow;
      }
    }

    for (var changed = 0; changed < 4; changed++) {
      final state = await awaitCurrent(_service.readSelectedState(selection));
      if (state == null) return null;
      if (state is! SelectedScanSnapshot) {
        throw const NativeFailure('invalid_selected_scan_state');
      }
      if (state.phase == SelectedScanPhase.scanReady && !state.consumed) {
        final receipt = await awaitCurrent(
          _service.consumeSelectedState(selection, state.revision),
        );
        if (receipt == null) return null;
        if (receipt == SelectedScanConsumeStatus.changed) continue;
      }
      if ((state.phase == SelectedScanPhase.error ||
              state.phase == SelectedScanPhase.revoked) &&
          !state.consumed) {
        SelectedScanConsumeStatus? receipt;
        try {
          receipt = await awaitCurrent(
            _service.consumeSelectedState(selection, state.revision),
          );
        } catch (_) {
          prepared.preserveSelectedTerminalCause(state);
          rethrow;
        }
        if (receipt == null) return null;
        if (receipt == SelectedScanConsumeStatus.changed) continue;
      }
      final terminal = prepared.applySelectedState(state);
      if (terminal != null) throw NativeFailure(terminal);
      return (phase: state.phase, revision: state.revision);
    }
    throw const NativeFailure('invalid_selected_scan_state');
  }

  void _activateSelectedReconciliation(
    UnifiedRequestSelection selection,
    PreparedUnifiedSelection prepared,
    int revision,
  ) {
    final previous = _selectedReconciliation;
    if (previous != null && !previous.closed) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    final binding = _SelectedReconciliation(selection, prepared, revision);
    _selectedReconciliation = binding;
    binding.periodic = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (_active) unawaited(_queueSelectedRead(binding));
    });
  }

  void _acceptSelectedHint(SelectedScanStateHint hint) {
    final binding = _selectedReconciliation;
    if (binding == null ||
        binding.closed ||
        hint.id != binding.selection.session.id ||
        hint.handle != binding.selection.selectedHandle ||
        hint.revision <= binding.lastRevision) {
      return;
    }
    unawaited(_queueSelectedRead(binding));
  }

  Future<void> _queueSelectedRead(_SelectedReconciliation binding) {
    if (binding.closed || !identical(_selectedReconciliation, binding)) {
      return Future<void>.value();
    }
    final pending = binding.inFlight;
    if (pending != null) {
      binding.queued = true;
      return pending;
    }
    final done = _performSelectedRead(binding);
    binding.inFlight = done;
    return done.whenComplete(() {
      if (identical(binding.inFlight, done)) binding.inFlight = null;
      if (binding.queued && !binding.closed) {
        binding.queued = false;
        scheduleMicrotask(() => unawaited(_queueSelectedRead(binding)));
      }
    });
  }

  Future<void> _performSelectedRead(_SelectedReconciliation binding) async {
    if (!binding.prepared.acceptsSelectedState) {
      _retireSelectedReconciliation(binding);
      return;
    }
    final selectedEpoch = binding.prepared.selectedStateEpoch;
    bool hasAuthority() =>
        !binding.closed &&
        identical(_selectedReconciliation, binding) &&
        binding.prepared.acceptsSelectedState &&
        binding.prepared.selectedStateEpoch == selectedEpoch;
    try {
      final reconciled = await _reconcileSelectedRequest(
        binding.selection,
        binding.prepared,
        isCurrent: hasAuthority,
      );
      if (reconciled == null) {
        if (!binding.prepared.acceptsSelectedState) {
          _retireSelectedReconciliation(binding);
        }
        return;
      }
      if (reconciled.revision > binding.lastRevision) {
        binding.lastRevision = reconciled.revision;
      }
      if (reconciled.phase != SelectedScanPhase.scanning) {
        _retireSelectedReconciliation(binding);
      }
    } catch (failure) {
      if (!hasAuthority()) {
        if (!binding.prepared.acceptsSelectedState) {
          _retireSelectedReconciliation(binding);
        }
        return;
      }
      _retireSelectedReconciliation(binding);
      await _cleanupPreparedSelection(
        binding.prepared,
        failure: failure is NativeFailure
            ? failure
            : const NativeFailure('unified_scan_unavailable'),
      );
      _notify();
    }
  }

  void _retireSelectedReconciliation(_SelectedReconciliation binding) {
    if (binding.closed) return;
    binding.closed = true;
    binding.periodic?.cancel();
    binding.periodic = null;
    binding.queued = false;
    if (identical(_selectedReconciliation, binding)) {
      _selectedReconciliation = null;
    }
  }

  Future<void> _cleanupSelectedReconciliation() async {
    final binding = _selectedReconciliation;
    if (binding == null || binding.closed) return;
    _retireSelectedReconciliation(binding);
    await _cleanupPreparedSelection(binding.prepared);
    _notify();
  }

  Future<void> _cleanupPreparedSelection(
    PreparedUnifiedSelection prepared, {
    NativeFailure? failure,
  }) async {
    try {
      if (await prepared.cleanup(failure: failure) !=
          PrivateCloseOutcome.failed) {
        return;
      }
    } catch (_) {
      // Cleanup failures are sticky and block the next private operation.
    }
    _cleanupFault = true;
    message = cleanupMessage;
  }

  void selectedOperationSettled() {
    final binding = _selectedReconciliation;
    if (binding != null && !binding.prepared.acceptsSelectedState) {
      _retireSelectedReconciliation(binding);
    }
  }

  Future<void> acknowledgeSelectedPresentation(
    UnifiedScanSelection selection,
  ) => _service.acknowledgePresentation(selection);

  Future<void> close() => _close();

  Future<void> _close({ControllerMessage? message}) {
    _applicationSettingsReturn = null;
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
      _settledOutcome = _cleanupFault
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
        failed =
            await prepared.cleanup(failure: current.preparedCleanupFailure) ==
            PrivateCloseOutcome.failed;
      } catch (_) {
        failed = true;
      }
    } else {
      UnifiedScanSession? session;
      try {
        session = current.session ?? await current.start;
      } on NativeFailure catch (failure) {
        final code = failure.code.startsWith('vault_')
            ? failure.code.substring('vault_'.length)
            : failure.code;
        failed = !const {
          'cancelled',
          'inactive',
          'busy',
          'denied',
          'expired',
          'unavailable',
          'camera_permission',
          'invalid_argument',
        }.contains(code);
      } catch (_) {
        failed = true;
      }
      if (session != null) {
        current.session = session;
        try {
          await _service.cancel(session);
          await _hiddenFrame();
          await _service.acknowledgeCancelledHidden(session);
        } catch (_) {
          failed = true;
        }
      }
    }
    if (failed) _cleanupFault = true;
    if (identical(_operation, current)) _operation = null;
    phase = _cleanupFault ? UnifiedScanPhase.blocked : UnifiedScanPhase.idle;
    if (_cleanupFault) message = cleanupMessage;
    _settledOutcome = _cleanupFault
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
      operation.deadline = deadline == null || candidate < deadline
          ? candidate
          : deadline;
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
    if (_disposed || !identical(_operation, operation)) {
      return Future<void>.value();
    }
    final pendingCleanup = operation.cleanup;
    if (pendingCleanup != null && !operation.privacyStartedCleanup) {
      return Future<void>.value();
    }
    final code = _normalizeSupportCode(supportCode ?? failure);
    if (pendingCleanup != null &&
        const {'cancelled', 'inactive'}.contains(code)) {
      return pendingCleanup;
    }
    final notice = UnifiedScanFailureNotice(
      message: message ?? _failureMessage(code),
      supportCode: code,
    );
    _terminalFailure ??= notice;
    if (pendingCleanup != null) {
      this.message = _terminalFailure!.message;
      _notify();
      return pendingCleanup;
    }
    if (operation.preparedCommitted) {
      operation.preparedCleanupFailure = failure is NativeFailure
          ? failure
          : const NativeFailure(_genericSupportCode);
    }
    return _close(message: _terminalFailure!.message);
  }

  String _normalizeSupportCode(Object failure) {
    final value = failure is NativeFailure ? failure.code : failure;
    final code = value is String && value.startsWith('vault_')
        ? value.substring('vault_'.length)
        : value;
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
    'scan_purpose_request_not_allowed' => const ControllerMessage(
      ControllerMessageCode.unifiedScanSigningRequest,
    ),
    'network_mismatch' => networkMismatchMessage,
    'invalid_input' => SharedRequestController.invalidInputMessage,
    'binding_mismatch' => SharedRequestController.bindingMismatchMessage,
    'mixed_purpose' => SharedRequestController.mixedPurposeMessage,
    'signing_failed' => SharedRequestController.signingFailedMessage,
    'external_sapling_recipient' =>
      SharedRequestController.externalSaplingRecipientMessage,
    'orchard_inflow' => SharedRequestController.orchardInflowMessage,
    'sapling_new_funds' => SharedRequestController.saplingNewFundsMessage,
    'unsupported_address' => SharedRequestController.unsupportedAddressMessage,
    'consensus_branch_expiry' =>
      SharedRequestController.consensusBranchExpiryMessage,
    'expiry_out_of_range' => SharedRequestController.expiryOutOfRangeMessage,
    'resource_limit' => SharedRequestController.resourceLimitMessage,
    'one_time_address_verification_disabled' =>
      SharedRequestController.oneTimeAddressVerificationDisabledMessage,
    'pq_transparent_signing_disabled' =>
      SharedRequestController.pqTransparentSigningDisabledMessage,
    'round_continuation_unavailable' => const ControllerMessage(
      ControllerMessageCode.roundContinuationUnavailable,
    ),
    'unsupported_qr' => unsupportedMessage,
    'unsupported_request' => const ControllerMessage(
      ControllerMessageCode.unsupportedRequest,
    ),
    'unsupported_version' => const ControllerMessage(
      ControllerMessageCode.unsupportedRequestVersion,
    ),
    'busy' => const ControllerMessage(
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

  void onLifecycle(
    AppLifecycleState state, {
    bool preservePermissionPrompt = false,
  }) {
    final settingsReturn = _applicationSettingsReturn;
    if (settingsReturn != null && state != AppLifecycleState.resumed) {
      if (_settingsReturnIsCurrent(settingsReturn)) {
        settingsReturn.leftForeground = true;
      } else {
        _applicationSettingsReturn = null;
      }
    }
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _wake();
      final selected = _selectedReconciliation;
      if (selected != null) {
        scheduleMicrotask(() => unawaited(_queueSelectedRead(selected)));
      }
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
      if (settingsReturn != null) {
        _retryAfterApplicationSettingsReturn(settingsReturn);
      }
    } else if (state == AppLifecycleState.inactive ||
        (preservePermissionPrompt &&
            phase == UnifiedScanPhase.permission &&
            state != AppLifecycleState.detached)) {
      _notify();
    } else if (state != AppLifecycleState.inactive &&
        _selectedReconciliation != null) {
      unawaited(_cleanupSelectedReconciliation());
    } else if (hasOwner || phase == UnifiedScanPhase.permission) {
      unawaited(close());
    } else {
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _applicationSettingsReturn = null;
    _timeout?.cancel();
    unawaited(_events.cancel());
    unawaited(_selectedHints.cancel());
    unawaited(_privacy.cancel());
    unawaited(_cleanupSelectedReconciliation());
    unawaited(close());
    super.dispose();
  }
}
