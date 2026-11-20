import 'package:flutter/services.dart';

import 'native_service.dart';
import 'privacy_events.dart' show isPrivateOperationId;

final class QrAutoClosePreference {
  const QrAutoClosePreference({
    required this.enabled,
    required this.revision,
    required this.retryRequired,
  });

  final bool enabled;
  final int revision;
  final bool retryRequired;
}

enum QrAutoCloseOutcome {
  committed,
  unchanged,
  unresolved,
  cancelled,
  denied,
  unavailable,
}

final class QrAutoCloseResult {
  const QrAutoCloseResult(this.preference, this.outcome);
  final QrAutoClosePreference preference;
  final QrAutoCloseOutcome outcome;
}

abstract interface class QrAutoCloseService {
  Future<QrAutoClosePreference> read();
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  });
  Future<void> cancel(String id);
}

/// Native storage and its exact preference transaction are authoritative. A lost
/// reply is resolved by reading native state, never by replaying a write.
final class PlatformQrAutoCloseService implements QrAutoCloseService {
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');

  @override
  Future<QrAutoClosePreference> read() async => _parse(
    await _invoke('qrAutoCloseRead', const {'version': 1}),
    const {'version', 'enabled', 'revision', 'retryRequired'},
  );

  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async {
    if (!isPrivateOperationId(id) || expectedRevision < 0) {
      throw const NativeFailure('qr_preference_unavailable');
    }
    final value = await _invoke('qrAutoCloseSet', {
      'version': 1,
      'id': id,
      'enabled': enabled,
      'expectedRevision': expectedRevision,
    });
    final preference = _parse(value, const {
      'version',
      'id',
      'enabled',
      'revision',
      'retryRequired',
      'outcome',
    });
    if (value is! Map || value['id'] != id) {
      throw const NativeFailure('qr_preference_unavailable');
    }
    final outcome = switch (value['outcome']) {
      'committed' => QrAutoCloseOutcome.committed,
      'unchanged' => QrAutoCloseOutcome.unchanged,
      'unresolved' => QrAutoCloseOutcome.unresolved,
      'cancelled' => QrAutoCloseOutcome.cancelled,
      'denied' => QrAutoCloseOutcome.denied,
      'unavailable' => QrAutoCloseOutcome.unavailable,
      _ => throw const NativeFailure('qr_preference_unavailable'),
    };
    if (outcome == QrAutoCloseOutcome.unresolved &&
        (!preference.enabled || !preference.retryRequired)) {
      throw const NativeFailure('qr_preference_unavailable');
    }
    return QrAutoCloseResult(preference, outcome);
  }

  @override
  Future<void> cancel(String id) async {
    if (!isPrivateOperationId(id)) {
      throw const NativeFailure('qr_preference_unavailable');
    }
    final value = await _invoke('qrAutoCloseCancel', {'version': 1, 'id': id});
    if (value is! Map ||
        value.length != 2 ||
        value['version'] != 1 ||
        !const {'closed', 'absent'}.contains(value['status'])) {
      throw const NativeFailure('qr_preference_unavailable');
    }
  }

  QrAutoClosePreference _parse(Object? value, Set<String> keys) {
    if (value is! Map ||
        value.length != keys.length ||
        !value.keys.every(keys.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['enabled'] is! bool ||
        value['revision'] is! int ||
        (value['revision'] as int) < 0 ||
        value['retryRequired'] is! bool) {
      throw const NativeFailure('qr_preference_unavailable');
    }
    return QrAutoClosePreference(
      enabled: value['enabled'] as bool,
      revision: value['revision'] as int,
      retryRequired: value['retryRequired'] as bool,
    );
  }

  Future<Object?> _invoke(String method, Map<String, Object> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (_) {
      throw const NativeFailure('qr_preference_unavailable');
    }
  }
}
