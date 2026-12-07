import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/native/secret_payload.dart';
import '../../../core/native/secret_route_client.dart';
import '../../../core/native/secret_route_contract.dart';

enum CredentialRoutePhase {
  absent,
  armed,
  active,
  checking,
  hidden,
  releasing,
  faulted,
}

/// One presentation owner, never an authentication or storage owner.
/// Input itself remains in the mounted form and its one-use transport payload.
final class CredentialRouteController extends ChangeNotifier {
  CredentialRouteController(this.client, {bool initiallyActive = true})
    : _foreground = initiallyActive {
    _subscription = client.events.listen(_receive);
  }

  final PlatformSecretRouteClient client;
  late final StreamSubscription<SecretRouteEvent> _subscription;
  CredentialRoutePhase _phase = CredentialRoutePhase.absent;
  CredentialRouteFrame? _frame;
  SecretRouteTicket? _ticket;
  SecretRouteEvent? _pendingFrame;
  VoidCallback? _retireInput;
  bool _foreground;
  bool _disposed = false;
  bool _armedFrameAcknowledged = false;
  bool _hiddenFrameAcknowledged = false;
  int _lastId = 0;

  CredentialRoutePhase get phase => _phase;
  CredentialRouteFrame? get frame => _frame;
  SecretRouteTicket? get ticket => _ticket;
  SecretRouteEvent? get pendingFrame => _pendingFrame;
  bool get inputEnabled =>
      !_disposed &&
      !client.rendererCleanupUncertain &&
      _foreground &&
      _phase == CredentialRoutePhase.active;

  /// Cooldown permits exit only after its disabled opaque frame has painted.
  /// It never grants input, submission or a method switch without activation.
  bool canPerform(CredentialAction action) {
    final frame = _frame;
    if (_disposed ||
        client.rendererCleanupUncertain ||
        !_foreground ||
        frame == null ||
        !frame.actions.contains(action)) {
      return false;
    }
    if (inputEnabled) return true;
    return _phase == CredentialRoutePhase.armed &&
        _armedFrameAcknowledged &&
        frame.feedback == CredentialFeedback.delayed &&
        (action == CredentialAction.back || action == CredentialAction.cancel);
  }

  bool get hasOpaquePresentation =>
      !_disposed &&
      _phase != CredentialRoutePhase.absent &&
      _phase != CredentialRoutePhase.releasing;
  bool get paintsCredential =>
      _phase == CredentialRoutePhase.armed ||
      _phase == CredentialRoutePhase.active ||
      _phase == CredentialRoutePhase.checking;

  /// Only an exact, safely concealed owner can hand off inert public chrome.
  bool isHiddenOwner(SecretRouteTicket owner) =>
      !_disposed &&
      _foreground &&
      !client.rendererCleanupUncertain &&
      _phase == CredentialRoutePhase.hidden &&
      _hiddenFrameAcknowledged &&
      _ticket?.sameOwner(owner) == true;

  bool _owns(SecretRouteTicket ticket) => !_disposed && _ticket == ticket;

  /// Register only the current form's synchronous input retirement, not its data.
  VoidCallback registerInputRetirement(
    SecretRouteTicket ticket,
    VoidCallback retire,
  ) {
    if (!_owns(ticket) ||
        (_phase != CredentialRoutePhase.armed && !inputEnabled)) {
      retire();
      return () {};
    }
    _retireInput = retire;
    return () {
      if (identical(_retireInput, retire)) _retireInput = null;
    };
  }

  bool _clearInput() {
    if (client.rendererCleanupUncertain) {
      _phase = CredentialRoutePhase.faulted;
      return false;
    }
    final retire = _retireInput;
    _retireInput = null;
    try {
      retire?.call();
      return true;
    } catch (_) {
      // Unknown input retirement is never a successful hidden-frame proof.
      client.markRendererCleanupUncertain();
      _phase = CredentialRoutePhase.faulted;
      return false;
    }
  }

  void _rejectPending() {
    _pendingFrame?.acknowledge(false);
    _pendingFrame = null;
  }

  void _receive(SecretRouteEvent event) {
    if (_disposed || !_foreground) {
      event.acknowledge(false);
      return;
    }
    switch (event) {
      case CredentialPresentation():
        final previous = _ticket;
        final next = event.ticket;
        final same = previous != null && previous.sameOwner(next);
        final allowed = same
            ? next.revision > previous.revision &&
                  _phase == CredentialRoutePhase.hidden &&
                  _hiddenFrameAcknowledged
            : next.id > _lastId &&
                  (_phase == CredentialRoutePhase.absent ||
                      (_phase == CredentialRoutePhase.hidden &&
                          _hiddenFrameAcknowledged));
        if (!allowed || !_clearInput()) {
          event.acknowledge(false);
          return;
        }
        _rejectPending();
        _lastId = next.id;
        _ticket = next;
        _frame = event.frame;
        _phase = CredentialRoutePhase.armed;
        _armedFrameAcknowledged = false;
        _hiddenFrameAcknowledged = false;
        _pendingFrame = event;
        notifyListeners();
      case CredentialActivation():
        final accepted =
            _owns(event.ticket) &&
            _phase == CredentialRoutePhase.armed &&
            _armedFrameAcknowledged &&
            _frame?.remainingMs == 0;
        if (accepted) {
          _phase = CredentialRoutePhase.active;
          notifyListeners();
        }
        event.acknowledge(accepted);
      case CredentialConcealment():
        final current = _ticket;
        final mayInstallBarrier =
            current == null &&
            _phase == CredentialRoutePhase.absent &&
            event.ticket.id > _lastId;
        final mayRetireCurrent =
            current != null &&
            current.sameOwner(event.ticket) &&
            event.ticket.revision > current.revision;
        if (!mayInstallBarrier && !mayRetireCurrent) {
          event.acknowledge(false);
          return;
        }
        _rejectPending();
        final cleared = _clearInput();
        _frame = null;
        _lastId = event.ticket.id;
        _ticket = event.ticket;
        _hiddenFrameAcknowledged = false;
        _armedFrameAcknowledged = false;
        _phase = cleared
            ? CredentialRoutePhase.hidden
            : CredentialRoutePhase.faulted;
        if (cleared) {
          _pendingFrame = event;
        } else {
          event.acknowledge(false);
        }
        notifyListeners();
      case CredentialRelease():
        if (!_owns(event.ticket) ||
            _phase != CredentialRoutePhase.hidden ||
            !_hiddenFrameAcknowledged) {
          event.acknowledge(false);
          return;
        }
        _rejectPending();
        _phase = CredentialRoutePhase.releasing;
        _pendingFrame = event;
        notifyListeners();
    }
  }

  /// Called only after the presenter's matching complete frame has been painted.
  void acknowledgeFrame(SecretRouteEvent event) {
    if (_disposed ||
        !_foreground ||
        !identical(_pendingFrame, event) ||
        !_owns(event.ticket)) {
      return;
    }
    final valid = switch (event) {
      CredentialPresentation() => _phase == CredentialRoutePhase.armed,
      CredentialConcealment() => _phase == CredentialRoutePhase.hidden,
      CredentialRelease() => _phase == CredentialRoutePhase.releasing,
      CredentialActivation() => false,
    };
    if (!valid) return;
    _pendingFrame = null;
    if (event is CredentialPresentation) {
      _armedFrameAcknowledged = true;
      if (_frame?.feedback == CredentialFeedback.delayed) notifyListeners();
    }
    if (event is CredentialConcealment) _hiddenFrameAcknowledged = true;
    if (event is CredentialRelease) {
      _frame = null;
      _ticket = null;
      _phase = CredentialRoutePhase.absent;
      notifyListeners();
    }
    event.acknowledge(true);
  }

  Future<void> submit(SecretPayload payload) async {
    final frame = _frame;
    final ticket = _ticket;
    if (!inputEnabled ||
        frame == null ||
        ticket == null ||
        payload.method != frame.method ||
        payload.hasConfirmation != frame.combinedPassword) {
      payload.dispose();
      return;
    }
    _phase = CredentialRoutePhase.checking;
    Future<SecretRouteStatus>? work;
    try {
      // Client synchronously seals and clears input before a form can unmount.
      work = client.submit(ticket, payload);
    } catch (_) {
      payload.dispose();
      _phase = CredentialRoutePhase.faulted;
    }
    _clearInput();
    notifyListeners();
    if (work != null) await _observeAdoption(ticket, work);
  }

  Future<void> perform(CredentialAction action) async {
    final ticket = _ticket;
    if (ticket == null || !canPerform(action)) {
      return;
    }
    _phase = CredentialRoutePhase.checking;
    if (!_clearInput()) {
      notifyListeners();
      return;
    }
    notifyListeners();
    try {
      await _observeAdoption(ticket, client.action(ticket, action));
    } catch (_) {
      if (_owns(ticket)) {
        _phase = CredentialRoutePhase.faulted;
        notifyListeners();
      }
    }
  }

  Future<void> _observeAdoption(
    SecretRouteTicket ticket,
    Future<SecretRouteStatus> work,
  ) async {
    try {
      final status = await work;
      if (_owns(ticket) && status != SecretRouteStatus.accepted) {
        _phase = CredentialRoutePhase.faulted;
        notifyListeners();
      }
    } catch (_) {
      if (_owns(ticket)) {
        _phase = CredentialRoutePhase.faulted;
        notifyListeners();
      }
    }
    // Acceptance is ownership transfer only. Native next-frame/terminal signals
    // remain the sole route forward; no automatic resubmission or local success.
  }

  void setForeground(bool active) {
    if (_disposed) return;
    _foreground = active;
    if (!active && _ticket != null) {
      final ticket = _ticket!;
      final hadInputFrame = _frame != null;
      final alreadyHidden =
          _phase == CredentialRoutePhase.hidden && _hiddenFrameAcknowledged;
      _rejectPending();
      final cleared = _clearInput();
      _frame = null;
      _armedFrameAcknowledged = false;
      // An OS-owned biometric prompt may make an already hidden route inactive.
      // Its completed hidden proof survives; no input is restored on return.
      _hiddenFrameAcknowledged = alreadyHidden;
      _phase = cleared
          ? CredentialRoutePhase.hidden
          : CredentialRoutePhase.faulted;
      if (hadInputFrame && !alreadyHidden) {
        // A Dart-only lifecycle change may never reach the native Activity.
        // Revoke its exact owner rather than restoring disposed input on resume.
        unawaited(
          _observeAdoption(
            ticket,
            Future<SecretRouteStatus>.sync(() => client.retire(ticket)),
          ),
        );
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _rejectPending();
    _clearInput();
    _frame = null;
    _ticket = null;
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
