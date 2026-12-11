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

  /// The standard vault's own state while an extra-word vault is open.
  (ConnectionObservation?, bool)? _standard;

  void observe(
    ConnectionObservation observation, {
    required String? session,
    bool eligible = true,
    bool hidden = false,
  }) {
    if (session == null) return;
    if (_session != session) {
      _session = session;
      _lastObservation = null;
      _detected = false;
      _standard = null;
    }
    if (hidden && !_hidden) {
      // The extra-word vault starts its own log; keep the standard vault's state aside.
      _standard = (_lastObservation, _detected);
      _lastObservation = null;
      _detected = false;
    } else if (!hidden && _hidden) {
      // Back in the standard vault: a network that stayed on is not recorded again,
      // but one that appeared while the extra-word vault was open is.
      final standard = _standard;
      _lastObservation = standard?.$1;
      _detected = standard?.$2 ?? false;
      _standard = null;
    }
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
