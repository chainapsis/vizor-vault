import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/native/credential_operation_client.dart';
import '../core/native/credential_operation_contract.dart';

/// One app-wide OS privacy handshake, independent of credential completion.
final class PrivacyCoverController extends ChangeNotifier {
  PrivacyCoverController(
    this.client, {
    required this.clearInput,
    this.released,
  }) {
    _events = client.privacyCovers.listen(_receive);
  }
  final CredentialOperationClient client;
  final VoidCallback clearInput;
  final VoidCallback? released;
  late final StreamSubscription<PrivacyCover> _events;
  PrivacyCover? _current;
  bool _covered = true,
      _foreground = true,
      _disposed = false,
      _cleanupUncertain = false;
  int _generation = 0;
  PrivacyCover? get current => _current;
  bool get covered => _covered;
  int get frameGeneration => _generation;

  void _receive(PrivacyCover next) {
    if (_disposed) return;
    final previous = _current;
    if (previous != null) {
      if (next == previous) {
        if (_covered) {
          ++_generation;
          notifyListeners();
        }
        return;
      }
      if (next.coverEpoch == previous.coverEpoch &&
          next.selectionEpoch == previous.selectionEpoch &&
          previous.state == PrivacyState.locked &&
          next.state == PrivacyState.open) {
        // Ordinary successful unlock changes a fact, never installs a cover.
        _current = next;
        if (_covered) {
          ++_generation;
          notifyListeners();
        }
        return;
      }
      if (!next.supersedes(previous)) return;
    }
    _current = next;
    ++_generation;
    // A public lock frame already replaced the wallet. Synchronize the
    // selection before restore admission, without releasing any existing cover.
    if (next.settledLock && !_covered) {
      notifyListeners();
      return;
    }
    _covered = true;
    try {
      clearInput();
    } catch (_) {
      _cleanupUncertain = true;
    }
    notifyListeners();
  }

  void setForeground(bool active) {
    _foreground = active;
    ++_generation;
    if (!active) {
      _covered = true;
      try {
        clearInput();
      } catch (_) {
        _cleanupUncertain = true;
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> acknowledgeFrame(
    PrivacyCover painted, {
    int? waitingMarkCanvas,
  }) async {
    if (_disposed ||
        _cleanupUncertain ||
        !_foreground ||
        !_covered ||
        _current != painted) {
      return;
    }
    final generation = _generation;
    try {
      final reply = await client.ready(
        painted,
        waitingMarkCanvas: waitingMarkCanvas,
      );
      if (_disposed ||
          !_foreground ||
          generation != _generation ||
          _current != painted) {
        return;
      }
      switch (reply) {
        case PrivacyReleased():
          _covered = false;
          released?.call();
          notifyListeners();
        case PrivacyUnsafe():
          break; // Native republishes when safe; no polling.
        case PrivacyStale(:final current):
          _receive(current);
      }
    } catch (_) {
      /* Native protection and the local opaque host stay closed. */
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    unawaited(_events.cancel());
    super.dispose();
  }
}
