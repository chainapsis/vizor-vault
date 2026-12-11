import 'dart:async';

import '../../connectivity/native/connection_state_client.dart';
import 'security_log_client.dart';

/// Consume existing observations only: no new radio query or inferred state.
/// One "Network detected" event is requested each time a network appears; native
/// sends it to the open vault's log (in memory for the extra-word vault).
final class SecurityLogSignals {
  SecurityLogSignals(this.client);
  final SecurityLogClient client;
  ConnectionObservation? _lastObservation;
  String? _session;
  bool _hidden = false;
  bool _detected = false;

  void observe(
    ConnectionObservation observation, {
    required String? session,
    bool eligible = true,
    bool hidden = false,
  }) {
    if (session == null) return;
    if (_session != session || (hidden && !_hidden)) {
      // A new selection, or an extra-word vault opening, starts its own log.
      _lastObservation = null;
      _detected = false;
    }
    // Returning to the standard vault keeps what the extra-word vault already saw, so a
    // network that stayed on is not recorded again.
    _session = session;
    _hidden = hidden;
    if (!eligible || identical(_lastObservation, observation)) return;
    _lastObservation = observation;
    final detected = switch (observation.support) {
      ConnectionSupport.iosPath =>
        observation.networkStatus == NetworkConnectionStatus.detected,
      ConnectionSupport.observed =>
        observation.wifi == ConnectionSetting.on ||
            observation.bluetooth == ConnectionSetting.on,
      _ => false,
    };
    final appeared = detected && !_detected;
    _detected = detected;
    if (appeared) _record(session, SecurityEventKind.network);
  }

  void ignored(String? session) {
    if (session != null) {
      _record(session, SecurityEventKind.ignored);
    }
  }

  void _record(String session, SecurityEventKind kind) {
    try {
      unawaited(client.recordSignal(session, kind).catchError((Object _) {}));
    } catch (_) {
      /* Local activity recording never changes the action result. */
    }
  }
}
