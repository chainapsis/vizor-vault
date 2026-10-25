import 'package:flutter/services.dart';

import 'address_service.dart';
import 'native_service.dart';
import 'privacy_events.dart';
import 'qr_lifetime.dart';
import 'shared_spend_service.dart';

const _stableUnifiedFailureCodes = {
  'inactive',
  'busy',
  'cancelled',
  'expired',
  'denied',
  'unavailable',
  'camera_permission',
  'network_mismatch',
  'resource_limit',
  'storage',
  'native',
};

final class UnifiedScanSession {
  const UnifiedScanSession._({
    required this.id,
    required this.handle,
    required this.generation,
    required this.lifetime,
  });

  final String id;
  final String handle;
  final int generation;
  final QrLifetime lifetime;

  factory UnifiedScanSession.fromReply(Object? value, String id) {
    final map = _exactMap(value, const {
      'version',
      'id',
      'handle',
      'generation',
      'phase',
      'lifetime',
    });
    if (!isPrivateOperationId(id) ||
        map['version'] is! int ||
        map['version'] != 1 ||
        map['id'] != id ||
        id == '0' * 64 ||
        map['phase'] != 'scanning' ||
        !isPrivateOperationId(map['handle']) ||
        map['handle'] == '0' * 64 ||
        map['generation'] is! int ||
        (map['generation'] as int) < 1 ||
        (map['generation'] as int) > 0x7fffffffffffffff) {
      throw const NativeFailure('invalid_unified_scan_session');
    }
    return UnifiedScanSession._(
      id: id,
      handle: map['handle'] as String,
      generation: map['generation'] as int,
      lifetime: _lifetime(map['lifetime']),
    );
  }
}

sealed class UnifiedScanEvent {
  const UnifiedScanEvent(this.id, this.handle, this.generation);

  final String id;
  final String handle;
  final int generation;

  factory UnifiedScanEvent.fromNative(Object? value) {
    try {
      final map = _exactMap(value, const {
        'version',
        'id',
        'handle',
        'generation',
        'phase',
        'result',
      });
      if (map['version'] is! int ||
          map['version'] != 1 ||
          !isPrivateOperationId(map['id']) ||
          map['id'] == '0' * 64 ||
          !isPrivateOperationId(map['handle']) ||
          map['handle'] == '0' * 64 ||
          map['generation'] is! int ||
          (map['generation'] as int) < 1 ||
          (map['generation'] as int) > 0x7fffffffffffffff) {
        throw const FormatException();
      }
      final id = map['id'] as String;
      final handle = map['handle'] as String;
      final generation = map['generation'] as int;
      return switch (map['phase']) {
        'unsupported' => _unsupported(map['result'], id, handle, generation),
        'candidate' => _candidate(map['result'], id, handle, generation),
        'error' => _error(map['result'], id, handle, generation),
        _ => throw const FormatException(),
      };
    } catch (failure) {
      if (failure is NativeFailure &&
          _stableUnifiedFailureCodes.contains(failure.code)) {
        rethrow;
      }
      throw const NativeFailure('invalid_unified_scan_event');
    }
  }

  /// Parses platform events without turning malformed foreign traffic into an
  /// unscoped stream error. A malformed event with a strict identity remains
  /// attributable so its owning controller can fail closed; one without a
  /// usable identity is ignored because it cannot authorize current cleanup.
  static UnifiedScanEvent? fromPlatform(Object? value) {
    try {
      return UnifiedScanEvent.fromNative(value);
    } catch (_) {
      final identity = _eventIdentity(value);
      return identity == null
          ? null
          : UnifiedScanInvalid._(
              identity.id,
              identity.handle,
              identity.generation,
            );
    }
  }

  static UnifiedScanUnsupported _unsupported(
    Object? value,
    String id,
    String handle,
    int generation,
  ) {
    final result = _exactMap(value, const {'code', 'detectedNetwork'});
    final code = switch (result['code']) {
      'unsupported_qr' => UnifiedScanGuidanceCode.unsupportedQr,
      'address_malformed' => UnifiedScanGuidanceCode.addressMalformed,
      'address_too_long' => UnifiedScanGuidanceCode.addressTooLong,
      'address_too_long_wrong_network' =>
        UnifiedScanGuidanceCode.addressTooLongWrongNetwork,
      'address_too_long_unavailable_network' =>
        UnifiedScanGuidanceCode.addressTooLongUnavailableNetwork,
      _ => throw const FormatException(),
    };
    final detected = switch (result['detectedNetwork']) {
      null => null,
      'mainnet' => UnifiedScanDetectedNetwork.mainnet,
      'testnet' => UnifiedScanDetectedNetwork.testnet,
      'regtest' => UnifiedScanDetectedNetwork.regtest,
      _ => throw const FormatException(),
    };
    final valid = switch (code) {
      UnifiedScanGuidanceCode.unsupportedQr ||
      UnifiedScanGuidanceCode.addressMalformed => detected == null,
      UnifiedScanGuidanceCode.addressTooLong =>
        detected == UnifiedScanDetectedNetwork.mainnet ||
            detected == UnifiedScanDetectedNetwork.testnet,
      UnifiedScanGuidanceCode.addressTooLongWrongNetwork =>
        detected == UnifiedScanDetectedNetwork.mainnet ||
            detected == UnifiedScanDetectedNetwork.testnet,
      UnifiedScanGuidanceCode.addressTooLongUnavailableNetwork =>
        detected == UnifiedScanDetectedNetwork.regtest,
    };
    if (!valid) throw const FormatException();
    return UnifiedScanUnsupported._(id, handle, generation, code, detected);
  }

  static UnifiedScanCandidate _candidate(
    Object? value,
    String id,
    String handle,
    int generation,
  ) {
    final result = _exactMap(value, const {'lifetime'});
    return UnifiedScanCandidate._(
      id,
      handle,
      generation,
      _lifetime(result['lifetime']),
    );
  }

  static UnifiedScanError _error(
    Object? value,
    String id,
    String handle,
    int generation,
  ) {
    final result = _exactMap(value, const {'code'});
    final code = result['code'];
    if (code is! String || !_stableUnifiedFailureCodes.contains(code)) {
      throw const FormatException();
    }
    return UnifiedScanError._(id, handle, generation, NativeFailure(code));
  }
}

enum UnifiedScanGuidanceCode {
  unsupportedQr,
  addressMalformed,
  addressTooLong,
  addressTooLongWrongNetwork,
  addressTooLongUnavailableNetwork,
}

enum UnifiedScanDetectedNetwork { mainnet, testnet, regtest }

final class UnifiedScanUnsupported extends UnifiedScanEvent {
  const UnifiedScanUnsupported._(
    super.id,
    super.handle,
    super.generation,
    this.code,
    this.detectedNetwork,
  );
  final UnifiedScanGuidanceCode code;
  final UnifiedScanDetectedNetwork? detectedNetwork;
}

final class UnifiedScanCandidate extends UnifiedScanEvent {
  const UnifiedScanCandidate._(
    super.id,
    super.handle,
    super.generation,
    this.lifetime,
  );

  final QrLifetime lifetime;
}

final class UnifiedScanError extends UnifiedScanEvent {
  const UnifiedScanError._(
    super.id,
    super.handle,
    super.generation,
    this.failure,
  );

  final NativeFailure failure;
}

final class UnifiedScanInvalid extends UnifiedScanEvent {
  const UnifiedScanInvalid._(super.id, super.handle, super.generation);
}

enum UnifiedRequestState { scanning, scanReady }

sealed class UnifiedScanSelection {
  const UnifiedScanSelection(this.selectedHandle);
  final String selectedHandle;

  factory UnifiedScanSelection.fromReply(
    Object? value,
    UnifiedScanSession session,
    QrLifetime maximumLifetime,
  ) {
    final map = _exactMap(
      value,
      value is Map && value['selection'] == 'request'
          ? const {
              'version',
              'id',
              'handle',
              'generation',
              'selection',
              'session',
              'requestState',
              'progress',
            }
          : const {
              'version',
              'id',
              'handle',
              'generation',
              'selection',
              'session',
            },
    );
    _requireIdentity(map, session);
    final UnifiedScanSelection selection;
    switch (map['selection']) {
      case 'request':
        final selected = SharedSpendScanSession.fromUnifiedReply(
          map['session'],
          session.id,
        );
        final state = switch (map['requestState']) {
          'scanning' => UnifiedRequestState.scanning,
          'scanReady' => UnifiedRequestState.scanReady,
          _ => throw const NativeFailure('invalid_unified_scan_selection'),
        };
        selection = UnifiedRequestSelection._(
          selected,
          state,
          UnifiedScanProgress.fromNative(map['progress']),
        );
      case 'address':
        selection = UnifiedAddressSelection._(
          AddressScanSession.fromReply(
            _asStringMap(map['session']),
            session.id,
          ),
        );
      default:
        throw const NativeFailure('invalid_unified_scan_selection');
    }
    if (selection.selectedHandle == '0' * 64 ||
        selection.selectedHandle == session.handle ||
        !_lifetimeDoesNotExtend(
          maximumLifetime,
          _selectionLifetime(selection),
        )) {
      throw const NativeFailure('invalid_unified_scan_selection');
    }
    return selection;
  }
}

/// Actual decoder counters from adoption, never inferred from a UR prefix.
final class UnifiedScanProgress {
  const UnifiedScanProgress._(this.uniqueFragments, this.expectedFragments);
  final int uniqueFragments;
  final int expectedFragments;

  factory UnifiedScanProgress.fromNative(Object? value) {
    final map = _exactMap(value, const {
      'uniqueFragments',
      'expectedFragments',
    });
    final unique = map['uniqueFragments'];
    final expected = map['expectedFragments'];
    if (unique is! int ||
        expected is! int ||
        unique < 1 ||
        unique > 512 ||
        expected < 1 ||
        expected > 180) {
      throw const NativeFailure('invalid_unified_scan_progress');
    }
    return UnifiedScanProgress._(unique, expected);
  }
}

final class UnifiedRequestSelection extends UnifiedScanSelection {
  UnifiedRequestSelection._(this.session, this.requestState, this.progress)
    : super(session.handle);
  final SharedSpendScanSession session;
  final UnifiedRequestState requestState;
  final UnifiedScanProgress progress;
}

final class UnifiedAddressSelection extends UnifiedScanSelection {
  UnifiedAddressSelection._(this.session) : super(session.handle);
  final AddressScanSession session;
}

abstract interface class UnifiedScanService {
  Stream<UnifiedScanEvent> get events;
  Stream<String> get privacyRevocations;
  Future<UnifiedScanSession> start(String id);
  Future<UnifiedScanSelection> acknowledgeHidden(
    UnifiedScanSession session,
    QrLifetime maximumLifetime,
  );
  Future<void> acknowledgeSelection(
    UnifiedScanSession session,
    UnifiedScanSelection selection,
  );
  Future<void> acknowledgePresentation(UnifiedScanSelection selection);
  Future<void> cancel(UnifiedScanSession session);
  Future<void> acknowledgeCancelledHidden(UnifiedScanSession session);
}

final class PlatformUnifiedScanService implements UnifiedScanService {
  PlatformUnifiedScanService()
    : _privacy = PlatformPrivacyEvents.instance,
      _channel = const MethodChannel('com.chainapsis.seal/native');

  final PlatformPrivacyEvents _privacy;
  final MethodChannel _channel;

  @override
  Stream<UnifiedScanEvent> get events => _privacy.unifiedScanEvents
      .map(UnifiedScanEvent.fromPlatform)
      .where((event) => event != null)
      .cast<UnifiedScanEvent>();

  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.unifiedScan);

  @override
  Future<UnifiedScanSession> start(String id) async {
    _requireId(id);
    return UnifiedScanSession.fromReply(
      await _invoke('startUnifiedScan', {'version': 1, 'id': id}),
      id,
    );
  }

  @override
  Future<UnifiedScanSelection> acknowledgeHidden(
    UnifiedScanSession session,
    QrLifetime maximumLifetime,
  ) async {
    return UnifiedScanSelection.fromReply(
      await _invoke('acknowledgeUnifiedScanHidden', _identity(session)),
      session,
      maximumLifetime,
    );
  }

  @override
  Future<void> acknowledgeSelection(
    UnifiedScanSession session,
    UnifiedScanSelection selection,
  ) => _expectStatus(
    'acknowledgeUnifiedScanSelection',
    {
      ..._identity(session),
      'selection': selection is UnifiedRequestSelection ? 'request' : 'address',
      'selectedHandle': selection.selectedHandle,
    },
    session,
    const {'adopted'},
  );

  @override
  Future<void> acknowledgePresentation(UnifiedScanSelection selection) async {
    final id = switch (selection) {
      UnifiedRequestSelection(:final session) => session.id,
      UnifiedAddressSelection(:final session) => session.id,
    };
    final kind = selection is UnifiedRequestSelection ? 'request' : 'address';
    final arguments = <String, dynamic>{
      'version': 1,
      'id': id,
      'handle': selection.selectedHandle,
      'selection': kind,
    };
    final map = _exactMap(
      await _invoke('acknowledgeScanPresentation', arguments),
      const {'version', 'id', 'handle', 'selection', 'status'},
    );
    if (map['version'] is! int ||
        map['version'] != 1 ||
        map['id'] != id ||
        map['handle'] != selection.selectedHandle ||
        map['selection'] != kind ||
        map['status'] != 'hidden') {
      throw const NativeFailure('invalid_scan_presentation_receipt');
    }
  }

  @override
  Future<void> cancel(UnifiedScanSession session) => _expectStatus(
    'cancelUnifiedScan',
    _identity(session),
    session,
    const {'revoked', 'absent'},
  );

  @override
  Future<void> acknowledgeCancelledHidden(UnifiedScanSession session) =>
      _expectStatus(
        'acknowledgeUnifiedScanCancelledHidden',
        _identity(session),
        session,
        const {'closed'},
      );

  Map<String, dynamic> _identity(UnifiedScanSession session) => {
    'version': 1,
    'id': session.id,
    'handle': session.handle,
    'generation': session.generation,
  };

  Future<void> _expectStatus(
    String method,
    Map<String, dynamic> arguments,
    UnifiedScanSession session,
    Set<String> statuses,
  ) async {
    final map = _exactMap(await _invoke(method, arguments), const {
      'version',
      'id',
      'handle',
      'generation',
      'status',
    });
    _requireIdentity(map, session);
    if (!statuses.contains(map['status'])) {
      throw const NativeFailure('unified_scan_cleanup');
    }
  }

  Future<Object?> _invoke(String method, Map<String, dynamic> arguments) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (failure) {
      throw NativeFailure(
        _stableUnifiedFailureCodes.contains(failure.code)
            ? failure.code
            : 'unified_scan_unavailable',
      );
    } catch (_) {
      throw const NativeFailure('unified_scan_unavailable');
    }
  }
}

Map<String, dynamic> _exactMap(Object? value, Set<String> keys) {
  if (value is! Map ||
      value.length != keys.length ||
      !value.keys.every(keys.contains)) {
    throw const NativeFailure('invalid_unified_scan_reply');
  }
  return Map<String, dynamic>.from(value);
}

Map<String, dynamic>? _asStringMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

void _requireId(String id) {
  if (!isPrivateOperationId(id) || id == '0' * 64) {
    throw const NativeFailure('invalid_unified_scan_session');
  }
}

void _requireIdentity(Map<String, dynamic> value, UnifiedScanSession session) {
  if (value['version'] is! int ||
      value['version'] != 1 ||
      value['id'] != session.id ||
      value['handle'] != session.handle ||
      value['generation'] is! int ||
      value['generation'] != session.generation) {
    throw const NativeFailure('invalid_unified_scan_reply');
  }
}

QrLifetime _lifetime(Object? value) {
  try {
    return QrLifetime.fromNative(value);
  } catch (_) {
    throw const NativeFailure('invalid_unified_scan_reply');
  }
}

QrLifetime _selectionLifetime(UnifiedScanSelection selection) =>
    switch (selection) {
      UnifiedRequestSelection(:final session) => session.lifetime,
      UnifiedAddressSelection(:final session) => session.lifetime,
    };

bool _lifetimeDoesNotExtend(QrLifetime maximum, QrLifetime selected) {
  if (maximum is UntimedQrLifetime) return selected is UntimedQrLifetime;
  return maximum is TimedQrLifetime &&
      selected is TimedQrLifetime &&
      selected.remaining <= maximum.remaining;
}

({String id, String handle, int generation})? _eventIdentity(Object? value) {
  if (value is! Map ||
      !isPrivateOperationId(value['id']) ||
      value['id'] == '0' * 64 ||
      !isPrivateOperationId(value['handle']) ||
      value['handle'] == '0' * 64 ||
      value['generation'] is! int ||
      (value['generation'] as int) < 1 ||
      (value['generation'] as int) > 0x7fffffffffffffff) {
    return null;
  }
  return (
    id: value['id'] as String,
    handle: value['handle'] as String,
    generation: value['generation'] as int,
  );
}
