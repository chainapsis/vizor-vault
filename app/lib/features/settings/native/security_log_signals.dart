import 'dart:async';

import '../../connectivity/native/connection_state_client.dart';
import 'security_log_client.dart';

/// Consume existing observations only: no new radio query or inferred state.
final class SecurityLogSignals {
  SecurityLogSignals(this.client);
  final SecurityLogClient client;
  ConnectionObservation? _lastObservation;
  String? _session;
  Set<SecurityEventKind> _active = {};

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
      _active = {};
    }
    if (!eligible && !hidden) return;
    final kinds = <SecurityEventKind>{};
    if (observation.support == ConnectionSupport.iosPath) {
      if (observation.networkStatus == NetworkConnectionStatus.detected) {
        if (observation.interfaces.contains(ConnectionInterface.wifi)) {
          kinds.add(SecurityEventKind.wifi);
        }
        if (observation.interfaces.contains(ConnectionInterface.cellular)) {
          kinds.add(SecurityEventKind.cellular);
        }
        if (kinds.isEmpty) kinds.add(SecurityEventKind.network);
      }
    } else if (observation.support == ConnectionSupport.observed) {
      if (observation.wifi == ConnectionSetting.on) {
        kinds.add(SecurityEventKind.wifi);
      }
      if (observation.bluetooth == ConnectionSetting.on) {
        kinds.add(SecurityEventKind.bluetooth);
      }
    }
    if (identical(_lastObservation, observation)) return;
    final added = kinds.difference(_active);
    _lastObservation = observation;
    _active = kinds;
    // Hidden observations are consumed for their underlying base session, but
    // ordinary Settings/setup observations remain eligible on arrival at Home.
    if (!hidden && eligible) {
      for (final kind in added) {
        _record(session, kind);
      }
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
