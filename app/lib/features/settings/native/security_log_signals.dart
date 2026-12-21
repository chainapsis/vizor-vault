import 'dart:async';

import '../../connectivity/native/connection_state_client.dart';
import 'security_log_client.dart';

/// Consume existing observations only: no new radio query or inferred state.
/// One "Network detected" event is requested each time a network appears; native
/// sends it to the open vault's log (in memory for the passphrase-account vault).
final class SecurityLogSignals {
  SecurityLogSignals(this.client);
  final SecurityLogClient client;
  ConnectionObservation? _lastObservation;
  String? _session;
  bool _hidden = false;
  bool _detected = false;

  /// The standard vault's network state, followed while an passphrase-account vault is open.
  bool _standardDetected = false;

  /// A network appeared for the standard vault while it was not open; recorded at its next Home.
  bool _standardAppeared = false;

  void observe(
    ConnectionObservation observation, {
    required String? session,
    bool eligible = true,
    bool hidden = false,
  }) {
    if (session == null) return;
    if (_session != session) {
      // A new selection (including after Lock) starts from nothing.
      _session = session;
      _lastObservation = null;
      _hidden = false;
      _detected = false;
      _standardDetected = false;
      _standardAppeared = false;
    }
    if (hidden && !_hidden) {
      // The passphrase-account vault starts its own log; the standard vault's state is followed aside.
      _standardDetected = _detected;
      _lastObservation = null;
      _detected = false;
    } else if (!hidden && _hidden) {
      // Back in the standard vault: a network that stayed on is not recorded again,
      // but one that appeared while the passphrase-account vault was open is, once.
      _detected = _standardDetected;
    }
    _hidden = hidden;
    if (!eligible) return;
    if (!hidden && _standardAppeared) {
      _standardAppeared = false;
      _record(session, SecurityEventKind.network);
    }
    if (identical(_lastObservation, observation)) return;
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
    if (hidden) {
      _standardAppeared |= detected && !_standardDetected;
      _standardDetected = detected;
    }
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
