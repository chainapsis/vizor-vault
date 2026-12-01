import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/native/privacy_event_client.dart';
import '../native/qr_auto_close_client.dart';
import '../../../core/copy/controller_messages.dart';

/// Presentation state only; native code owns the commit.
final class QrAutoCloseController extends ChangeNotifier {
  QrAutoCloseController(this._service);

  final QrAutoCloseClient _service;
  QrAutoClosePreference? preference;
  ControllerMessage? message;
  // Unknown native state must never be painted as enabled. The adjacent
  // unchecked message and retry action remain the authority until a read.
  bool get enabled => preference?.enabled ?? false;
  bool get available => preference != null;
  bool get retryRequired => preference?.retryRequired ?? true;
  bool get busy => _loading || _closing || _id != null;
  bool get changing => _closing || _id != null;
  String? get operationId => _id;
  String? _id;
  bool _loading = false;
  bool _closing = false;
  bool _active = true;
  bool _disposed = false;
  int _epoch = 0;
  Completer<void>? _resume;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    if (_disposed || busy || !_active) return;
    _loading = true;
    final epoch = ++_epoch;
    _notify();
    try {
      final observed = await _service.read();
      if (_disposed || epoch != _epoch) return;
      preference = observed;
      message = observed.retryRequired
          ? const ControllerMessage(ControllerMessageCode.qrSettingUnconfirmed)
          : null;
    } catch (_) {
      if (!_disposed && epoch == _epoch) {
        preference = null;
        message = const ControllerMessage(
          ControllerMessageCode.qrSettingUnchecked,
        );
      }
    } finally {
      if (!_disposed && epoch == _epoch) {
        _loading = false;
        _notify();
      }
    }
  }

  Future<void> set(bool value) async {
    final current = preference;
    if (_disposed || busy || !_active || current == null) return;
    if (value == current.enabled && !current.retryRequired) return;
    final id = newPrivateOperationId();
    final epoch = ++_epoch;
    _id = id;
    message = null;
    _notify();
    try {
      final result = await _service.set(
        id,
        enabled: value,
        expectedRevision: current.revision,
      );
      // Native has already committed or rejected this exact operation. Its
      // reply may precede the framework's resumed notification.
      while (!_disposed && _id == id && !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed || epoch != _epoch || _id != id) return;
      preference = result.preference;
      message = switch (result.outcome) {
        QrAutoCloseOutcome.committed when !result.preference.retryRequired =>
          null,
        QrAutoCloseOutcome.cancelled || QrAutoCloseOutcome.denied => null,
        _ => const ControllerMessage(
          ControllerMessageCode.qrSettingUnconfirmed,
        ),
      };
    } catch (_) {
      if (!_disposed && epoch == _epoch && _id == id) {
        // A transport failure can follow a successful commit. Read once; do
        // not retry authorization or claim the old value was preserved.
        try {
          final observed = await _service.read();
          if (!_disposed && epoch == _epoch && _id == id) preference = observed;
        } catch (_) {
          if (!_disposed && epoch == _epoch && _id == id) preference = null;
        }
        if (!_disposed && epoch == _epoch && _id == id) {
          message = const ControllerMessage(
            ControllerMessageCode.qrSettingCheckBeforeContinuing,
          );
        }
      }
    } finally {
      if (epoch == _epoch && _id == id) {
        _id = null;
        _notify();
      }
    }
  }

  Future<void> cancel() async {
    final id = _id;
    if (id == null) return;
    final epoch = ++_epoch;
    _closing = true;
    _id = null;
    _resume?.complete();
    _resume = null;
    try {
      await _service.cancel(id);
    } catch (_) {
      // Keep the visible value conservative until a new authoritative read.
      if (!_disposed && epoch == _epoch) {
        preference = null;
        message = const ControllerMessage(
          ControllerMessageCode.qrSettingUnconfirmed,
        );
      }
    } finally {
      if (epoch == _epoch) _closing = false;
    }
    _notify();
  }

  void onLifecycle(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _resume?.complete();
      _resume = null;
    } else if (state != AppLifecycleState.inactive && _id != null) {
      unawaited(cancel());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(cancel());
    super.dispose();
  }
}
