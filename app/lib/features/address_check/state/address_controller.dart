import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/native/private_operation.dart';

import '../native/address_check_client.dart';
import '../../scanning/native/camera_permission_client.dart';
import '../../../core/native/native_client.dart';
import '../../../core/qr/qr_lifetime.dart';
import '../../../core/native/custody_fault.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/copy/controller_messages.dart';

enum AddressPhase {
  idle,
  permission,
  starting,
  scanning,
  verifying,
  presenting,
  closing,
  blocked,
}

class _AddressOperation {
  _AddressOperation(this.id, this.openedAt);
  final String id;
  final Duration openedAt;
  QrLifetime? lifetime;
  Duration? deadline;
  bool expired(Duration now) =>
      lifetime is TimedQrLifetime && deadline != null && now >= deadline!;
  AddressScanSession? session;
  Future<void> Function()? confirmPresentation;
  Future<void>? presentationConfirmation;
  bool presentationPending = false;
  bool selectedPresentation = false;
  AddressVerification? pending;
  Future<void>? cleanup;
  int? cleanupGeneration;
  bool awaitingNativeFailure = false;
  CustodyFault? terminalFault;
}

final class AddressAdoption {
  const AddressAdoption._(this._operation);
  final _AddressOperation _operation;
}

final class AddressAdoptionCommit {
  const AddressAdoptionCommit._(this._adoption, this._deadline);
  final AddressAdoption _adoption;
  final Duration? _deadline;
}

Duration Function() _clock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

class AddressController extends ChangeNotifier {
  AddressController(
    this._service, {
    required Future<void> Function() waitForHiddenFrame,
    CameraPermissionClient? camera,
    Duration Function()? now,
  }) : _hiddenFrame = waitForHiddenFrame,
       _camera = camera ?? PlatformCameraPermissionClient(),
       _now = now ?? _clock() {
    _privacy = _service.privacyRevocations.listen((id) {
      final current = _operation;
      if (current?.id == id) {
        if (phase == AddressPhase.verifying && current!.cleanup == null) {
          current.awaitingNativeFailure = true;
        }
        unawaited(close(message: addressCheckClosedMessage));
      }
    });
  }
  final AddressCheckClient _service;
  final CameraPermissionClient _camera;
  final Future<void> Function() _hiddenFrame;
  final Duration Function() _now;
  late final StreamSubscription<String> _privacy;
  static const lifetime = Duration(seconds: 120);
  static const addressCheckClosedMessage = ControllerMessage(
    ControllerMessageCode.addressCheckClosed,
  );
  static const expiredMessage = ControllerMessage(
    ControllerMessageCode.addressCheckExpired,
  );
  static const cleanupMessage = ControllerMessage(
    ControllerMessageCode.addressCleanupUnconfirmed,
  );
  _AddressOperation? _operation;
  Timer? _timeout;
  Completer<void>? _resume;
  int _generation = 0;
  bool _active = true, _disposed = false, _cleanupFault = false;
  CustodyFault? _custodyFault;
  AddressPhase phase = AddressPhase.idle;
  AddressVerification? verification;
  ControllerMessage? message;
  PrivateCloseOutcome? _settledOutcome;
  PrivateCloseOutcome? get settledOutcome => _settledOutcome;
  bool get hasOwner => _operation != null;
  bool get hasCleanupFault => _cleanupFault;
  CustodyFault? get custodyFault => _custodyFault;
  bool get presentationPending => _operation?.presentationPending == true;
  bool get covered => !_active;
  bool get busy =>
      !_active ||
      const {
        AddressPhase.permission,
        AddressPhase.starting,
        AddressPhase.verifying,
        AddressPhase.closing,
      }.contains(phase);
  bool get canStart =>
      !_disposed &&
      _active &&
      !_cleanupFault &&
      _custodyFault == null &&
      phase == AddressPhase.idle &&
      !hasOwner;
  String? get operationId => _operation?.id;
  String? get scanHandle =>
      phase == AddressPhase.scanning ? _operation?.session?.handle : null;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  bool _current(_AddressOperation current) =>
      !_disposed && identical(_operation, current) && current.cleanup == null;

  AddressAdoption prepareUnifiedSelection(
    AddressScanSession session, {
    required Future<void> Function() confirmPresentation,
  }) {
    if (_disposed ||
        !_active ||
        _cleanupFault ||
        _custodyFault != null ||
        phase != AddressPhase.idle ||
        _operation != null) {
      throw const NativeFailure('invalid_address_session');
    }
    ++_generation;
    final current = _AddressOperation(session.id, _now())
      ..session = session
      ..presentationPending = true
      ..selectedPresentation = true
      ..confirmPresentation = confirmPresentation
      ..lifetime = session.lifetime;
    if (session.lifetime case TimedQrLifetime(:final remaining)) {
      current.deadline = _now() + remaining;
    }
    _operation = current;
    return AddressAdoption._(current);
  }

  AddressAdoptionCommit prepareUnifiedSelectionCommit(
    AddressAdoption adoption,
    QrLifetime maximumLifetime,
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !_active ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        phase != AddressPhase.idle) {
      throw const NativeFailure('invalid_address_session');
    }
    final selected = current.lifetime;
    Duration? deadline;
    if (selected is UntimedQrLifetime && maximumLifetime is UntimedQrLifetime) {
      deadline = null;
    } else if (selected is TimedQrLifetime &&
        maximumLifetime is TimedQrLifetime &&
        current.deadline != null) {
      final candidate = _now() + maximumLifetime.remaining;
      deadline = candidate < current.deadline! ? candidate : current.deadline;
      if (_now() >= deadline!) throw const NativeFailure('expired');
    } else {
      throw const NativeFailure('invalid_address_session');
    }
    return AddressAdoptionCommit._(adoption, deadline);
  }

  void commitUnifiedSelection(AddressAdoptionCommit prepared) {
    final current = prepared._adoption._operation;
    if (_disposed ||
        !_active ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        phase != AddressPhase.idle) {
      throw const NativeFailure('invalid_address_session');
    }
    current.deadline = prepared._deadline;
    _settledOutcome = null;
    message = null;
    phase = AddressPhase.verifying;
    _notify();
    unawaited(_verify(current));
  }

  Future<void> acknowledgeRenderedResult(AddressVerification result) async {
    final current = _operation;
    if (current == null ||
        !current.presentationPending ||
        current.presentationConfirmation != null ||
        !_current(current) ||
        !_active ||
        phase != AddressPhase.presenting ||
        !identical(verification, result)) {
      return;
    }
    try {
      await _hiddenFrame();
      if (!_current(current) || !_active || !identical(verification, result)) {
        return;
      }
      await _confirmSelectedPresentation(current);
      if (!_current(current) || !_active || !identical(verification, result)) {
        return;
      }
      _notify();
    } catch (_) {
      if (_current(current)) {
        await close(message: addressCheckClosedMessage);
      }
    }
  }

  Future<void> _confirmSelectedPresentation(_AddressOperation current) {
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

  Future<void> start() async {
    if (!canStart) return;
    _settledOutcome = null;
    final generation = ++_generation;
    phase = AddressPhase.permission;
    message = null;
    _notify();
    try {
      final allowed = await _camera.requestPermission();
      while (!_disposed && generation == _generation && !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed || generation != _generation) return;
      if (!allowed) {
        phase = AddressPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraPermissionRequired,
        );
        _notify();
        return;
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        phase = AddressPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraAccessReturnAndRetry,
        );
        _notify();
      }
      return;
    }
    final current = _AddressOperation(newPrivateOperationId(), _now());
    _operation = current;
    phase = AddressPhase.starting;
    _notify();
    try {
      final session = await _service.start(current.id);
      if (!_current(current)) {
        await current.cleanup;
        return;
      }
      if (!_active || current.expired(_now())) {
        await close(message: expiredMessage);
        return;
      }
      if (session.id != current.id) {
        throw const NativeFailure('invalid_address_session');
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
      phase = AddressPhase.scanning;
      _notify();
    } catch (failure) {
      if (_current(current)) await _failed(failure);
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
        phase != AddressPhase.scanning ||
        current?.id != id ||
        current?.session?.handle != handle) {
      return;
    }
    if (current!.expired(_now())) {
      unawaited(close(message: expiredMessage));
      return;
    }
    if (result.length != 3 ||
        !result.keys.every(const {'ok', 'handle', 'status'}.contains) ||
        result['ok'] != true ||
        result['handle'] != handle ||
        !const {
          'addressAccepted',
          'addressInvalid',
        }.contains(result['status'])) {
      unawaited(
        close(
          message: const ControllerMessage(
            ControllerMessageCode.addressScanUnreadable,
          ),
        ),
      );
      return;
    }
    if (result['status'] == 'addressInvalid') {
      message = const ControllerMessage(
        ControllerMessageCode.addressNetworkOrFormatMismatch,
      );
      _notify();
      return;
    }
    phase = AddressPhase.verifying;
    message = null;
    _notify();
    unawaited(_verify(current));
  }

  Future<void> _verify(_AddressOperation current) async {
    try {
      // The native camera confirms its stopped state before emitting acceptance.
      // Remove the platform view before checking the native viewing context.
      await _hiddenFrame();
      if (!_current(current)) return;
      if (!_active || current.expired(_now())) {
        await close(message: expiredMessage);
        return;
      }
      final value = await _service.verify(current.id, current.session!.handle);
      if (!_current(current)) {
        value.close();
        return;
      }
      current.pending = value;
      while (_current(current) && !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (!_current(current)) {
        value.close();
        return;
      }
      if (current.expired(_now()) || value.isClosed) {
        await close(message: expiredMessage);
        return;
      }
      current.pending = null;
      verification = value;
      phase = AddressPhase.presenting;
      _notify();
    } catch (failure) {
      if (_current(current)) {
        await _failed(failure);
      } else if ((current.awaitingNativeFailure || failure is CustodyFault) &&
          current.cleanup != null &&
          _generation == current.cleanupGeneration) {
        if (failure is CustodyFault) current.terminalFault ??= failure;
        // Native cover/revocation can precede a verification error. Retain
        // its explanation only after cleanup and only for this last operation.
        await current.cleanup;
        if (!_disposed &&
            _operation == null &&
            _generation == current.cleanupGeneration) {
          if (failure is NativeFailure && failure.code == 'vault_storage') {
            _cleanupFault = true;
          }
          _custodyFault ??= current.terminalFault;
          phase = _cleanupFault || _custodyFault != null
              ? AddressPhase.blocked
              : AddressPhase.idle;
          message = _cleanupFault ? cleanupMessage : _failureMessage(failure);
          _notify();
        }
      }
    }
  }

  ControllerMessage _failureMessage(Object failure) => switch (failure) {
    NativeFailure(code: 'vault_expired' || 'expired') => expiredMessage,
    NativeFailure(code: 'vault_cancelled' || 'cancelled') =>
      const ControllerMessage(ControllerMessageCode.addressCheckClosed),
    NativeFailure(code: 'vault_denied' || 'denied') => const ControllerMessage(
      ControllerMessageCode.addressCheckFailed,
    ),
    CustodyFault() => const ControllerMessage(
      ControllerMessageCode.protectedVaultAccessFailed,
    ),
    _ => const ControllerMessage(ControllerMessageCode.addressCheckFailed),
  };

  Future<void> _failed(Object failure) {
    if (failure is CustodyFault) _custodyFault ??= failure;
    if (failure is NativeFailure && failure.code == 'vault_storage') {
      _cleanupFault = true;
    }
    return close(message: _failureMessage(failure));
  }

  Future<void> close({ControllerMessage? message}) {
    final current = _operation;
    if (current?.cleanup case final pending?) return pending;
    if (current != null || phase == AddressPhase.permission) ++_generation;
    _wake();
    _timeout?.cancel();
    _timeout = null;
    verification?.close();
    verification = null;
    current?.pending?.close();
    current?.pending = null;
    this.message = message;
    if (current == null) {
      _settledOutcome = _cleanupFault || _custodyFault != null
          ? PrivateCloseOutcome.failed
          : PrivateCloseOutcome.released;
      phase = _cleanupFault || _custodyFault != null
          ? AddressPhase.blocked
          : AddressPhase.idle;
      _notify();
      return Future<void>.value();
    }
    final done = Completer<void>();
    current.cleanup = done.future;
    current.cleanupGeneration = _generation;
    phase = AddressPhase.closing;
    _notify();
    unawaited(Future<void>.microtask(() => _cleanup(current, done)));
    return done.future;
  }

  Future<PrivateCloseOutcome> closePresentation() async {
    await close();
    final outcome = _settledOutcome;
    if (outcome != null) return outcome;
    _cleanupFault = true;
    return PrivateCloseOutcome.failed;
  }

  Future<void> _cleanup(_AddressOperation current, Completer<void> done) async {
    try {
      await _service.cancel(current.id);
      await _hiddenFrame();
      if (current.selectedPresentation) {
        await _confirmSelectedPresentation(current);
      }
      await _service.acknowledgeHidden(current.id);
    } catch (_) {
      _cleanupFault = true;
    }
    if (identical(_operation, current)) _operation = null;
    _custodyFault ??= current.terminalFault;
    phase = _cleanupFault || _custodyFault != null
        ? AddressPhase.blocked
        : AddressPhase.idle;
    if (_cleanupFault) message = cleanupMessage;
    _settledOutcome = _cleanupFault || _custodyFault != null
        ? PrivateCloseOutcome.failed
        : PrivateCloseOutcome.released;
    _notify();
    done.complete();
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
      const {AddressPhase.idle, AddressPhase.blocked}.contains(phase);

  /// Clears semantic custody failure only after the app's exact receipt and
  /// fresh empty proof. A cleanup fault cannot be cleared through retirement.
  void acceptVerifiedVaultRetirement() {
    if (!canAcceptVerifiedRetirement) {
      throw const NativeFailure('vault_storage');
    }
    ++_generation;
    _custodyFault = null;
    message = null;
    phase = AddressPhase.idle;
    _notify();
  }

  void onLifecycle(
    AppLifecycleState state, {
    bool preservePermissionPrompt = false,
  }) {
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
    } else if ((state == AppLifecycleState.inactive ||
            (preservePermissionPrompt &&
                state != AppLifecycleState.detached)) &&
        phase == AddressPhase.permission) {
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
