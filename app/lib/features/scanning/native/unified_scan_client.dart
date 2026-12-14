import '../../../core/wallet/wallet_context.dart';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import '../../address_check/native/address_check_client.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/generated/vault_native_status.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../signing/native/signing_round_client.dart';

enum UnifiedScanPurpose { any, address }

final _stableUnifiedFailureCodes = {
  ...VaultNativeStatus.values
      .where((status) => status != VaultNativeStatus.pqTransparentNotOwned)
      .map((status) => status.refusalName)
      .whereType<String>(),
  'context_changed',
  'inactive',
  'busy',
  'cancelled',
  'expired',
  'denied',
  'unavailable',
  'camera_permission',
  'unsupported_qr',
  'storage',
  'native',
  'scan_purpose_request_not_allowed',
};

final class UnifiedScanSession {
  const UnifiedScanSession._({
    required this.id,
    required this.handle,
    required this.generation,
  });

  final String id;
  final String handle;
  final int generation;

  factory UnifiedScanSession.fromReply(Object? value, String id) {
    final map = _exactMap(value, const {
      'version',
      'id',
      'handle',
      'generation',
      'phase',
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
      'payment_link' => UnifiedScanGuidanceCode.paymentLink,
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
      UnifiedScanGuidanceCode.paymentLink ||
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
    _exactMap(value, const <String>{});
    return UnifiedScanCandidate._(id, handle, generation);
  }

  static UnifiedScanError _error(
    Object? value,
    String id,
    String handle,
    int generation,
  ) {
    final result = _exactMap(
      value,
      value is Map && value.containsKey('nativeStatus')
          ? const {'nativeStatus'}
          : const {'code'},
    );
    final failure = result.containsKey('nativeStatus')
        ? NativeFailure.fromNativeStatus(result['nativeStatus'])
        : null;
    final code = failure?.code ?? result['code'];
    if (code is! String || !_stableUnifiedFailureCodes.contains(code)) {
      throw const FormatException();
    }
    return UnifiedScanError._(
      id,
      handle,
      generation,
      failure ?? NativeFailure(code),
    );
  }
}

enum UnifiedScanGuidanceCode {
  unsupportedQr,
  paymentLink,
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
  const UnifiedScanCandidate._(super.id, super.handle, super.generation);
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
          UnifiedScanProgress.fromNative(
            map['progress'],
            maximumUniqueFragments: 512,
            maximumExpectedFragments: 180,
          ),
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
        selection.selectedHandle == session.handle) {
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

  factory UnifiedScanProgress.fromNative(
    Object? value, {
    int maximumUniqueFragments = 512,
    int maximumExpectedFragments = 180,
  }) {
    final map = _exactMap(value, const {
      'uniqueFragments',
      'expectedFragments',
    });
    final unique = map['uniqueFragments'];
    final expected = map['expectedFragments'];
    if (unique is! int ||
        expected is! int ||
        unique < 1 ||
        unique > maximumUniqueFragments ||
        expected < 1 ||
        expected > maximumExpectedFragments) {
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

enum SelectedScanPhase { scanning, scanReady, error, revoked }

sealed class SelectedScanState {
  const SelectedScanState(this.id, this.handle);

  final String id;
  final String handle;

  factory SelectedScanState.fromReply(
    Object? value,
    UnifiedRequestSelection selection,
  ) {
    try {
      if (value is! Map || value['status'] is! String) {
        throw const FormatException();
      }
      final status = value['status'] as String;
      if (status == 'retired' || status == 'absent') {
        final map = _exactMap(value, const {
          'version',
          'id',
          'handle',
          'status',
        });
        _requireSelectedIdentity(map, selection);
        return SelectedScanUnavailable._(
          selection.session.id,
          selection.selectedHandle,
          status == 'retired'
              ? SelectedScanUnavailableStatus.retired
              : SelectedScanUnavailableStatus.absent,
        );
      }
      if (status != 'snapshot') throw const FormatException();
      final phase = switch (value['phase']) {
        'scanning' => SelectedScanPhase.scanning,
        'scanReady' => SelectedScanPhase.scanReady,
        'error' => SelectedScanPhase.error,
        'revoked' => SelectedScanPhase.revoked,
        _ => throw const FormatException(),
      };
      final hasProgress =
          phase == SelectedScanPhase.scanning ||
          phase == SelectedScanPhase.scanReady;
      final map = _exactMap(
        value,
        hasProgress
            ? const {
                'version',
                'id',
                'handle',
                'status',
                'revision',
                'phase',
                'consumed',
                'progress',
              }
            : {
                'version',
                'id',
                'handle',
                'status',
                'revision',
                'phase',
                'consumed',
                if (value.containsKey('nativeStatus'))
                  'nativeStatus'
                else
                  'code',
              },
      );
      _requireSelectedIdentity(map, selection);
      final revision = map['revision'];
      final consumed = map['consumed'];
      if (revision is! int ||
          revision < 1 ||
          revision > 0x7fffffffffffffff ||
          consumed is! bool) {
        throw const FormatException();
      }
      if (hasProgress) {
        return SelectedScanSnapshot._(
          selection.session.id,
          selection.selectedHandle,
          revision,
          phase,
          consumed,
          progress: UnifiedScanProgress.fromNative(
            map['progress'],
            maximumUniqueFragments: 512,
            maximumExpectedFragments: 180,
          ),
        );
      }
      final rawFailure = map.containsKey('nativeStatus')
          ? _selectedNativeFailure(map['nativeStatus'])
          : null;
      if (rawFailure != null && phase != SelectedScanPhase.error) {
        throw const FormatException();
      }
      final code = rawFailure?.code ?? map['code'];
      if (code is! String || !_stableUnifiedFailureCodes.contains(code)) {
        throw const FormatException();
      }
      return SelectedScanSnapshot._(
        selection.session.id,
        selection.selectedHandle,
        revision,
        phase,
        consumed,
        failure: rawFailure ?? NativeFailure(code),
      );
    } catch (failure) {
      if (failure is NativeFailure &&
          failure.code == 'invalid_selected_scan_state') {
        rethrow;
      }
      throw const NativeFailure('invalid_selected_scan_state');
    }
  }
}

final class SelectedScanSnapshot extends SelectedScanState {
  const SelectedScanSnapshot._(
    super.id,
    super.handle,
    this.revision,
    this.phase,
    this.consumed, {
    this.progress,
    this.failure,
  });

  final int revision;
  final SelectedScanPhase phase;
  final bool consumed;
  final UnifiedScanProgress? progress;
  final NativeFailure? failure;
  String? get code => failure?.code;
  VaultNativeStatus? get nativeStatus => failure?.nativeStatus;
}

NativeFailure _selectedNativeFailure(Object? value) {
  final failure = NativeFailure.fromNativeStatus(value);
  // The iOS selected-event mailbox previously folded other request causes to
  // its generic refusal; Android retained them. Preserve that presentation at
  // the consumer while both native mailboxes retain the original number.
  if (defaultTargetPlatform == TargetPlatform.iOS &&
      !const {
        VaultNativeStatus.networkMismatch,
        VaultNativeStatus.resourceLimit,
        VaultNativeStatus.oneTimeAddressVerificationDisabled,
        VaultNativeStatus.pqTransparentSigningDisabled,
      }.contains(failure.nativeStatus)) {
    return NativeFailure('native', nativeStatus: failure.nativeStatus);
  }
  return failure;
}

enum SelectedScanUnavailableStatus { retired, absent }

final class SelectedScanUnavailable extends SelectedScanState {
  const SelectedScanUnavailable._(super.id, super.handle, this.status);

  final SelectedScanUnavailableStatus status;
}

final class SelectedScanStateHint {
  const SelectedScanStateHint._(this.id, this.handle, this.revision);

  final String id;
  final String handle;
  final int revision;

  static SelectedScanStateHint? fromPlatform(Object? value) {
    if (value is! Map ||
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'id', 'handle', 'revision'}.contains,
        ) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !isPrivateOperationId(value['id']) ||
        value['id'] == '0' * 64 ||
        !isPrivateOperationId(value['handle']) ||
        value['handle'] == '0' * 64 ||
        value['revision'] is! int ||
        (value['revision'] as int) < 1 ||
        (value['revision'] as int) > 0x7fffffffffffffff) {
      return null;
    }
    return SelectedScanStateHint._(
      value['id'] as String,
      value['handle'] as String,
      value['revision'] as int,
    );
  }
}

enum SelectedScanConsumeStatus { consumed, changed }

abstract interface class UnifiedScanClient {
  Stream<UnifiedScanEvent> get events;
  Stream<SelectedScanStateHint> get selectedStateHints;
  Stream<String> get privacyRevocations;
  Future<UnifiedScanSession> start(
    String id, {
    required UnifiedScanPurpose purpose,
  });
  Future<UnifiedScanSelection> adopt(UnifiedScanSession session);
  Future<void> acknowledgeSelection(
    UnifiedScanSession session,
    UnifiedScanSelection selection,
  );
  Future<SelectedScanState> readSelectedState(
    UnifiedRequestSelection selection,
  );
  Future<SelectedScanConsumeStatus> consumeSelectedState(
    UnifiedRequestSelection selection,
    int revision,
  );
  Future<void> acknowledgePresentation(UnifiedScanSelection selection);
  Future<void> cancel(UnifiedScanSession session);
  Future<void> acknowledgeCancelledHidden(UnifiedScanSession session);
}

final class PlatformUnifiedScanClient implements UnifiedScanClient {
  PlatformUnifiedScanClient({required this.selectedContext})
    : _privacy = PlatformPrivacyEventClient.instance,
      _channel = PlatformCapabilityClient.channel;

  final WalletContextIdentity? Function() selectedContext;
  final PlatformPrivacyEventClient _privacy;
  final MethodChannel _channel;

  @override
  Stream<UnifiedScanEvent> get events => _privacy.unifiedScanEvents
      .map(UnifiedScanEvent.fromPlatform)
      .where((event) => event != null)
      .cast<UnifiedScanEvent>();
  @override
  Stream<SelectedScanStateHint> get selectedStateHints => _privacy
      .selectedScanStateChanges
      .map(SelectedScanStateHint.fromPlatform)
      .where((hint) => hint != null)
      .cast<SelectedScanStateHint>();

  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.unifiedScan);

  @override
  Future<UnifiedScanSession> start(
    String id, {
    required UnifiedScanPurpose purpose,
  }) async {
    _requireId(id);
    return UnifiedScanSession.fromReply(
      await _invoke('startUnifiedScan', {
        'version': 2,
        'id': id,
        'purpose': purpose.name,
      }),
      id,
    );
  }

  @override
  Future<UnifiedScanSelection> adopt(UnifiedScanSession session) async {
    return UnifiedScanSelection.fromReply(
      await _invoke('adoptUnifiedScan', _identity(session)),
      session,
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
  Future<SelectedScanState> readSelectedState(
    UnifiedRequestSelection selection,
  ) async => SelectedScanState.fromReply(
    await _invoke('readSelectedScanState', _selectedIdentity(selection)),
    selection,
  );

  @override
  Future<SelectedScanConsumeStatus> consumeSelectedState(
    UnifiedRequestSelection selection,
    int revision,
  ) async {
    if (revision < 1 || revision > 0x7fffffffffffffff) {
      throw const NativeFailure('invalid_selected_scan_consume');
    }
    final arguments = <String, dynamic>{
      ..._selectedIdentity(selection),
      'revision': revision,
    };
    final map = _exactMap(
      await _invoke('consumeSelectedScanState', arguments),
      const {'version', 'id', 'handle', 'revision', 'status'},
    );
    _requireSelectedIdentity(map, selection);
    if (map['revision'] is! int || map['revision'] != revision) {
      throw const NativeFailure('invalid_selected_scan_consume');
    }
    return switch (map['status']) {
      'consumed' => SelectedScanConsumeStatus.consumed,
      'changed' => SelectedScanConsumeStatus.changed,
      _ => throw const NativeFailure('invalid_selected_scan_consume'),
    };
  }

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

  Map<String, dynamic> _selectedIdentity(UnifiedRequestSelection selection) => {
    'version': 1,
    'id': selection.session.id,
    'handle': selection.selectedHandle,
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
      final context =
          const {
            'startUnifiedScan',
            'adoptUnifiedScan',
            'readSelectedScanState',
            'consumeSelectedScanState',
          }.contains(method)
          ? WalletContextCall(selectedContext)
          : null;
      final value = await _channel.invokeMethod<Object?>(
        method,
        context?.arguments(arguments) ?? arguments,
      );
      return context?.unwrap(value) ?? value;
    } on PlatformException catch (failure) {
      if (failure.code == 'vault_native_status') {
        try {
          final native = NativeFailure.fromNativeStatusReply(failure.details);
          if (_stableUnifiedFailureCodes.contains(native.code)) throw native;
        } on FormatException {
          throw const NativeFailure('unified_scan_unavailable');
        }
        throw const NativeFailure('unified_scan_unavailable');
      }
      throw NativeFailure(
        _platformUnifiedFailureCode(failure.code) ?? 'unified_scan_unavailable',
        diagnostic: NativeSupportDiagnostic.tryParse(failure.details),
      );
    } on NativeFailure {
      rethrow;
    } catch (_) {
      throw const NativeFailure('unified_scan_unavailable');
    }
  }
}

String? _platformUnifiedFailureCode(String value) {
  final code = value.startsWith('vault_')
      ? value.substring('vault_'.length)
      : value;
  return _stableUnifiedFailureCodes.contains(code) ? code : null;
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

void _requireSelectedIdentity(
  Map<String, dynamic> value,
  UnifiedRequestSelection selection,
) {
  if (value['version'] is! int ||
      value['version'] != 1 ||
      value['id'] != selection.session.id ||
      value['handle'] != selection.selectedHandle) {
    throw const NativeFailure('invalid_selected_scan_state');
  }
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
