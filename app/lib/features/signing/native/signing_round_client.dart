import '../../../core/native/generated/vault_native_status.dart';
import '../../../core/wallet/wallet_context.dart';
import '../../../core/native/credential_operation_client.dart';
import '../../../core/native/credential_operation_contract.dart';
import '../../../core/native/credential_operation_start.dart';

import 'package:flutter/services.dart';

import '../../../core/native/custody_fault.dart';
import '../../../core/native/biometric_policy_change.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_projection_failure.dart';
import '../../../core/native/privacy_event_client.dart';
import '../../../core/qr/qr_frame.dart';
import '../../../core/qr/response_limits.dart';
import '../../../core/review/spend_review.dart';

final _stableErrorCodes = {
  ...VaultNativeStatus.values
      .map((status) => status.refusalName)
      .whereType<String>(),
  ...biometricPolicyChangeCodes,
  'inactive',
  'busy',
  'cancelled',
  'expired',
  'denied',
  'unavailable',
  'already_exists',
  'missing',
  'corrupt',
  'custody_missing',
  'custody_corrupt',
  'storage',
  'native',
  'camera_permission',
};

sealed class SharedRequestBinding {
  const SharedRequestBinding();

  String get handle;
  String get reviewHash;
  Map<String, String> toChannelValue();
}

final class SharedRoundBinding extends SharedRequestBinding {
  factory SharedRoundBinding.fromNative(Object? value) {
    try {
      final fields = _exactMap(value, const {'reviewId', 'binding'});
      return SharedRoundBinding._(
        reviewId: _hex64(fields['reviewId']),
        reviewBinding: _hex64(fields['binding']),
      );
    } catch (_) {
      throw const NativeFailure('shared_spend_cleanup');
    }
  }

  const SharedRoundBinding._({
    required this.reviewId,
    required this.reviewBinding,
  });

  final String reviewId;
  final String reviewBinding;

  @override
  String get handle => reviewId;

  @override
  String get reviewHash => reviewBinding;

  @override
  Map<String, String> toChannelValue() => {
    'reviewId': reviewId,
    'binding': reviewBinding,
  };
}

final class SharedSpendScanSession {
  const SharedSpendScanSession._({
    required this.id,
    required this.handle,
    required this.replacementCandidate,
    required this.signingRound,
  });
  final String id;
  final String handle;
  final bool replacementCandidate;
  final bool signingRound;

  factory SharedSpendScanSession.fromUnifiedReply(Object? value, String id) {
    try {
      final reply = _exactMap(value, const {
        'version',
        'id',
        'handle',
        'phase',

        'replacementCandidate',
        'signingRound',
      });
      if (reply['version'] is! int ||
          reply['version'] != 1 ||
          reply['id'] != id ||
          reply['phase'] != 'scanning' ||
          reply['replacementCandidate'] != false ||
          reply['signingRound'] != true) {
        throw const FormatException();
      }
      return SharedSpendScanSession._(
        id: id,
        handle: _hex64(reply['handle']),

        replacementCandidate: false,
        signingRound: true,
      );
    } catch (_) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
  }
}

final class SharedSpendResponse {
  factory SharedSpendResponse.fromNativeReply(String id, Object? value) {
    _requireId(id, 'invalid_shared_spend_response');
    return _response(id, value);
  }

  const SharedSpendResponse._({
    required this.id,
    required this.displayId,
    required this.canonicalBytes,
    required this.frameCount,
    required this.coarserFrameCounts,
    required this.repairFrameCount,
  });
  final String id;
  final String displayId;
  final int canonicalBytes;
  final int frameCount;

  /// Rust indexes originals and parity contiguously at each density.
  final List<int> coarserFrameCounts;
  final int repairFrameCount;

  bool matchesProjection(NativeSigningRoundReview review) {
    if (review.purpose == NativeSigningRoundPurpose.keySwitch) {
      final packedFrames =
          1 + (canonicalBytes - 1) ~/ ResponseLimits.responseFragmentBytes;
      return canonicalBytes <= review.projectedResponseBytes &&
          frameCount <= review.projectedResponseFragments &&
          frameCount == packedFrames &&
          coarserFrameCounts.isEmpty;
    }
    return frameCount == review.projectedResponseFragments &&
        coarserFrameCounts.isNotEmpty ==
            (frameCount * 2 <= ResponseLimits.maximumCycleFrames);
  }

  int get primarySlots => frameCount + repairFrameCount;

  int? countForSlot(int index) {
    if (index < 0) return null;
    if (index < primarySlots) return frameCount;
    if (coarserFrameCounts.isEmpty) return null;
    final count = coarserFrameCounts.single;
    return index < primarySlots + 2 * count ? count : null;
  }
}

final class SharedSpendResponseFrame {
  factory SharedSpendResponseFrame.fromNativeReply(
    SharedSpendResponse response,
    int index,
    Object? value,
  ) {
    final id = response.id;
    final count = response.countForSlot(index);
    if (count == null) throw const NativeFailure('invalid_shared_spend_frame');
    var adopted = false;
    Uint8List? ownedModules;
    try {
      _throwMethodError(value, id);
      final reply = _reply(value, const {
        'version',
        'id',
        'displayId',
        'index',
        'count',
        'size',
        'modules',
      }, 'invalid_shared_spend_frame');
      if (reply['version'] is! int ||
          reply['version'] != 1 ||
          reply['id'] != id ||
          reply['displayId'] != response.displayId ||
          reply['index'] is! int ||
          reply['index'] != index ||
          reply['count'] is! int ||
          reply['count'] != count) {
        throw const NativeFailure('invalid_shared_spend_frame');
      }
      try {
        final QrFrame frame;
        final size = reply['size'];
        final modules = reply['modules'];
        if (size is! int ||
            size < 21 ||
            size > ResponseLimits.maximumSide ||
            size % 4 != 1 ||
            modules is! Uint8List ||
            modules.length != (size * size + 7) >> 3) {
          throw const NativeFailure('invalid_shared_spend_frame');
        }
        // The codec view is unowned. Only this bounded copy becomes the
        // frame's mutable, erasable storage.
        ownedModules = Uint8List.fromList(modules);
        frame = QrFrame.fromNativeBytes(size, ownedModules);
        adopted = true;
        return SharedSpendResponseFrame._(
          id: id,
          displayId: response.displayId,
          index: index,
          count: count,
          frame: frame,
        );
      } catch (_) {
        throw const NativeFailure('invalid_shared_spend_frame');
      }
    } finally {
      if (!adopted && ownedModules != null) {
        ownedModules.fillRange(0, ownedModules.length, 0);
      }
    }
  }

  const SharedSpendResponseFrame._({
    required this.id,
    required this.displayId,
    required this.index,
    required this.count,
    required this.frame,
  });
  final String id;
  final String displayId;
  final int index;
  final int count;
  final QrFrame frame;

  void close() => frame.close();
}

sealed class SharedRoundScanOutcome {
  const SharedRoundScanOutcome();
}

final class SharedRoundReviewed extends SharedRoundScanOutcome {
  const SharedRoundReviewed(this.ready, {this.replaced = false});
  final SharedRoundReviewReady ready;
  final bool replaced;
}

final class SharedRoundReplay extends SharedRoundScanOutcome {
  const SharedRoundReplay(this.response);
  final SharedSpendResponse response;
}

sealed class SharedSpendEvent {
  const SharedSpendEvent(this.id);
  final String id;

  static SharedSpendEvent fromNative(Object? value) {
    try {
      final envelope = _exactMap(value, const {
        'version',
        'kind',
        'id',
        'phase',
        'result',
      });
      if (envelope['version'] is! int ||
          envelope['version'] != 1 ||
          envelope['kind'] != 'sharedSpend') {
        throw const FormatException();
      }
      final id = _hex64(envelope['id']);
      final result = envelope['result'];
      return switch (envelope['phase']) {
        'scanProgress' => _scanProgress(id, result),
        'scanReady' => _scanReady(id, result),
        'revoked' => _revoked(id, result),
        'error' => _error(id, result),
        'cleanupDelayed' => _cleanupDelayed(id, result),
        _ => throw const FormatException(),
      };
    } catch (failure) {
      if (failure is NativeFailure &&
          _stableErrorCodes.contains(failure.code)) {
        rethrow;
      }
      throw const NativeFailure('invalid_shared_spend_event');
    }
  }
}

final class SharedSpendScanProgress extends SharedSpendEvent {
  const SharedSpendScanProgress._(
    super.id, {
    required this.uniqueFragments,
    required this.expectedFragments,
  });
  final int uniqueFragments;
  final int expectedFragments;
}

final class SharedSpendScanReady extends SharedSpendEvent {
  const SharedSpendScanReady._(super.id, {required this.handle});
  final String handle;
}

sealed class SharedReviewReady {
  const SharedReviewReady(this.id);
  final String id;

  SharedRequestBinding get binding;
  SpendNetwork get network;
  String get accountCommitmentHex;
}

final class SharedRoundReviewReady extends SharedReviewReady {
  factory SharedRoundReviewReady.fromNativeReply(Object? value, String id) {
    final fields = _reply(value, const {
      'version',
      'id',
      'outcome',
      'phase',
      'ownerId',
      'reviewId',
      'binding',
      'review',
    }, 'shared_spend_cleanup');
    if (fields['version'] is! int ||
        fields['version'] != 1 ||
        fields['id'] != id ||
        fields['phase'] != 'reviewing' ||
        !const {'reviewed', 'replaced'}.contains(fields['outcome'])) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    final binding = SharedRoundBinding.fromNative({
      'reviewId': fields['reviewId'],
      'binding': fields['binding'],
    });
    return SharedRoundReviewReady._(
      _hex64(fields['ownerId']),
      binding: binding,
      review: _reviewProjection(fields['review'], binding.reviewBinding),
    );
  }

  const SharedRoundReviewReady._(
    super.id, {
    required this.binding,
    required this.review,
  });

  @override
  final SharedRoundBinding binding;
  final NativeSigningRoundReview review;

  @override
  SpendNetwork get network => review.network;

  @override
  String get accountCommitmentHex => review.accountCommitmentHex;
}

NativeSigningRoundReview _reviewProjection(Object? value, String binding) {
  try {
    return NativeSigningRoundReview.fromNative(value, expectedBinding: binding);
  } on ReviewProjectionFailure {
    // These typed decoding failures retain the bounded native refusal. Other
    // malformed model facts keep their existing parser failure path.
    throw const NativeFailure('native');
  }
}

enum SharedSpendRevocationCause { capture, other }

final class SharedSpendRevoked extends SharedSpendEvent {
  const SharedSpendRevoked._(super.id, this.cause);
  final SharedSpendRevocationCause cause;
}

/// Native cleanup is still draining past its notice deadline. This is not a
/// cleanup result: the terminal reply still settles the close.
final class SharedSpendCleanupDelayed extends SharedSpendEvent {
  const SharedSpendCleanupDelayed._(super.id);
}

final class SharedSpendError extends SharedSpendEvent {
  const SharedSpendError._(super.id, this.failure);
  final NativeFailure failure;
  String get code => failure.code;
}

enum SigningScanCancelStatus { revoked, absent }

final class SigningScanCancelOutcome {
  const SigningScanCancelOutcome({
    required this.status,
    required this.retained,
  });

  final SigningScanCancelStatus status;
  final bool retained;
}

abstract interface class SigningRoundClient {
  Stream<SharedSpendEvent> get events;
  Future<SharedSpendScanSession> start(String id);
  void prepareAdoptedSession(SharedSpendScanSession session);
  Future<SharedRoundScanOutcome> acknowledgeRoundScanHidden(
    String id,
    String handle,
  );
  Future<SharedSpendResponse> finish(String id, SharedRequestBinding binding);
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  );
  Future<SigningScanCancelOutcome> cancel(String id, {String? handle});
  Future<void> concealResponse(String id, String displayId);
  Future<SharedSpendResponse> redisplayResponse(String id);
  Future<bool> cancelReview(String id, SharedRoundBinding binding);
  Future<void> terminate(String id);
}

final class PlatformSigningRoundClient implements SigningRoundClient {
  PlatformSigningRoundClient({
    this.credentialOperations,
    required this.selectedContext,
  }) : _privacy = PlatformPrivacyEventClient.instance,
       _channel = PlatformCapabilityClient.channel;

  final CredentialOperationRunner? credentialOperations;
  final WalletContextIdentity? Function() selectedContext;
  final PlatformPrivacyEventClient _privacy;
  final MethodChannel _channel;
  String? _roundScanId;

  @override
  Stream<SharedSpendEvent> get events =>
      _privacy.sharedSpendEvents.map(SharedSpendEvent.fromNative);

  @override
  Future<SharedSpendScanSession> start(String id) async {
    _requireId(id, 'invalid_shared_spend_session');
    final value = await _invoke('startSigningScan', {'version': 1, 'id': id});
    _throwMethodError(value, id);
    final reply = _reply(value, const {
      'version',
      'id',
      'handle',
      'phase',

      'replacementCandidate',
      'signingRound',
    }, 'invalid_shared_spend_session');
    if (reply['version'] is! int ||
        reply['version'] != 1 ||
        reply['id'] != id ||
        reply['phase'] != 'scanning' ||
        reply['replacementCandidate'] is! bool ||
        reply['signingRound'] != true) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    final session = SharedSpendScanSession._(
      id: id,
      handle: _requireHex(reply['handle'], 'invalid_shared_spend_session'),
      replacementCandidate: reply['replacementCandidate'] as bool,
      signingRound: true,
    );
    _roundScanId = id;
    return session;
  }

  @override
  void prepareAdoptedSession(SharedSpendScanSession session) {
    _requireId(session.id, 'invalid_shared_spend_session');
    _requireId(session.handle, 'invalid_shared_spend_session');
    if (session.replacementCandidate || !session.signingRound) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    _roundScanId = session.id;
  }

  @override
  Future<SharedRoundScanOutcome> acknowledgeRoundScanHidden(
    String id,
    String handle,
  ) async {
    _requireId(id, 'shared_spend_cleanup');
    _requireId(handle, 'shared_spend_cleanup');
    final value = await _invoke('acknowledgeSigningScanHidden', {
      'version': 1,
      'id': id,
      'handle': handle,
    });
    _throwMethodError(value, id);
    if (value is! Map || value['version'] != 1 || value['id'] != id) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    if (_roundScanId != id) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    switch (value['outcome']) {
      case 'reviewed':
      case 'replaced':
        return SharedRoundReviewed(
          SharedRoundReviewReady.fromNativeReply(value, id),
          replaced: value['outcome'] == 'replaced',
        );
      case 'replay':
        final fields = _reply(value, const {
          'version',
          'id',
          'outcome',
          'phase',
          'ownerId',
          'displayId',
          'canonicalBytes',
          'frameCount',
          'coarserFrameCounts',
          'repairFrameCount',
        }, 'shared_spend_cleanup');
        if (fields['phase'] != 'response') {
          throw const NativeFailure('shared_spend_cleanup');
        }
        final ownerId = _hex64(fields['ownerId']);
        final response = Map<String, dynamic>.of(fields)
          ..remove('outcome')
          ..remove('ownerId')
          ..['id'] = ownerId;
        return SharedRoundReplay(
          SharedSpendResponse.fromNativeReply(ownerId, response),
        );
      default:
        throw const NativeFailure('shared_spend_cleanup');
    }
  }

  @override
  Future<SharedSpendResponse> finish(
    String id,
    SharedRequestBinding binding,
  ) async {
    _requireId(id, 'invalid_shared_spend_response');
    if (binding is! SharedRoundBinding) {
      throw const NativeFailure('invalid_shared_spend_response');
    }
    final context = WalletContextCall(selectedContext);
    try {
      final receipt = await runCredentialOperation(
        credentialOperations,
        CredentialFlow.signing,
        'finishSharedSpend',
        context.arguments({
          'version': 1,
          'id': id,
          ...binding.toChannelValue(),
        }),
        checkPurposeFailure: (value) {
          if (value is Map && value['kind'] == 'sharedSpend') {
            _throwMethodError(context.unwrap(value), id);
          }
        },
      );
      if (receipt.outcome == CredentialOutcome.cancelled &&
          receipt.value == null) {
        throw const NativeFailure('cancelled');
      }
      final value = context.unwrap(credentialPurposeValue(receipt));
      _throwMethodError(value, id);
      try {
        return SharedSpendResponse.fromNativeReply(id, value);
      } catch (_) {
        throw const NativeFailure('invalid_shared_spend_response');
      }
    } on PlatformException catch (failure) {
      throw _platformFailure(failure);
    }
  }

  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) async {
    _requireId(id, 'invalid_shared_spend_frame');
    final count = response.countForSlot(index);
    if (response.id != id || count == null) {
      throw const NativeFailure('invalid_shared_spend_frame');
    }
    final value = await _invoke('sharedSpendResponseFrame', {
      'version': 1,
      'id': id,
      'displayId': response.displayId,
      'index': index,
    });
    return SharedSpendResponseFrame.fromNativeReply(response, index, value);
  }

  @override
  Future<SigningScanCancelOutcome> cancel(String id, {String? handle}) async {
    _requireId(id, 'shared_spend_cleanup');
    if (handle != null && !isPrivateOperationId(handle)) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    final arguments = <String, dynamic>{'version': 1, 'id': id};
    if (handle != null) arguments['handle'] = handle;
    final value = await _invoke('cancelSigningScan', arguments);
    _throwMethodError(value, id);
    final reply = _reply(value, const {
      'version',
      'id',
      'status',
      'retained',
    }, 'shared_spend_cleanup');
    if (reply['version'] is! int ||
        reply['version'] != 1 ||
        reply['id'] != id ||
        !const {'revoked', 'absent'}.contains(reply['status']) ||
        reply['retained'] is! bool) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    if (_roundScanId == id) _roundScanId = null;
    return SigningScanCancelOutcome(
      status: reply['status'] == 'revoked'
          ? SigningScanCancelStatus.revoked
          : SigningScanCancelStatus.absent,
      retained: reply['retained'] as bool,
    );
  }

  @override
  Future<void> concealResponse(String id, String displayId) => _close(
    'concealSharedSpendResponse',
    id,
    displayId: displayId,
    statuses: const {'hidden', 'absent'},
    includeDisplay: true,
  );

  @override
  Future<SharedSpendResponse> redisplayResponse(String id) async {
    _requireId(id, 'invalid_shared_spend_response');
    final value = await _invoke('redisplaySharedSpendResponse', {
      'version': 1,
      'id': id,
    });
    _throwMethodError(value, id);
    try {
      return SharedSpendResponse.fromNativeReply(id, value);
    } catch (_) {
      throw const NativeFailure('invalid_shared_spend_response');
    }
  }

  @override
  Future<bool> cancelReview(String id, SharedRoundBinding binding) async {
    _requireId(id, 'shared_spend_cleanup');
    final value = await _invoke('cancelSharedSpendReview', {
      'version': 1,
      'id': id,
      'reviewId': binding.reviewId,
    });
    _throwMethodError(value, id);
    final reply = _reply(value, const {
      'version',
      'id',
      'status',
      'retained',
    }, 'shared_spend_cleanup');
    if (reply['version'] != 1 ||
        reply['id'] != id ||
        !const {'cancelled', 'absent'}.contains(reply['status']) ||
        reply['retained'] is! bool) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    return reply['retained'] as bool;
  }

  @override
  Future<void> terminate(String id) => _close(
    'terminateSigningOperation',
    id,
    displayId: null,
    statuses: const {'closed', 'absent'},
    includeDisplay: false,
  );

  Future<void> _close(
    String method,
    String id, {
    required String? displayId,
    required Set<String> statuses,
    required bool includeDisplay,
  }) async {
    _requireId(id, 'shared_spend_cleanup');
    final value = await _invoke(method, {
      'version': 1,
      'id': id,
      if (includeDisplay) 'displayId': displayId,
    });
    _throwMethodError(value, id);
    final reply = _reply(value, const {
      'version',
      'id',
      'status',
    }, 'shared_spend_cleanup');
    if (reply['version'] is! int ||
        reply['version'] != 1 ||
        reply['id'] != id ||
        !statuses.contains(reply['status'])) {
      throw const NativeFailure('shared_spend_cleanup');
    }
  }

  NativeFailure _platformFailure(PlatformException failure) {
    if (failure.code == 'vault_native_status') {
      try {
        return NativeFailure.fromNativeStatusReply(failure.details);
      } on FormatException {
        return const NativeFailure('invalid_shared_spend_event');
      }
    }
    final diagnostic = NativeSupportDiagnostic.tryParse(failure.details);
    return CustodyFault.fromCode(failure.code, diagnostic: diagnostic) ??
        NativeFailure(
          _platformErrorCode(failure.code) ?? 'shared_spend_unavailable',
          diagnostic: diagnostic,
        );
  }

  Future<Map<dynamic, dynamic>?> _invoke(
    String method,
    Map<String, dynamic> arguments,
  ) async {
    try {
      final context =
          const {
            'startSigningScan',
            'acknowledgeSigningScanHidden',
            'sharedSpendResponseFrame',
            'redisplaySharedSpendResponse',
          }.contains(method)
          ? WalletContextCall(selectedContext)
          : null;
      final value = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        method,
        context?.arguments(arguments) ?? arguments,
      );
      return context?.unwrap(value) ?? value;
    } on PlatformException catch (failure) {
      throw _platformFailure(failure);
    } catch (failure) {
      if (failure is NativeFailure) rethrow;
      throw const NativeFailure('shared_spend_unavailable');
    }
  }
}

SharedSpendScanProgress _scanProgress(String id, Object? value) {
  final result = _exactMap(value, const {
    'uniqueFragments',
    'expectedFragments',
  });
  final unique = result['uniqueFragments'];
  final expected = result['expectedFragments'];
  if (unique is! int ||
      unique < 1 ||
      unique > ResponseLimits.requestUniqueFragments ||
      expected is! int ||
      expected < 1 ||
      unique > expected ||
      expected > ResponseLimits.requestSourceParts) {
    throw const FormatException();
  }
  return SharedSpendScanProgress._(
    id,
    uniqueFragments: unique,
    expectedFragments: expected,
  );
}

SharedSpendScanReady _scanReady(String id, Object? value) {
  final result = _exactMap(value, const {'handle'});
  return SharedSpendScanReady._(id, handle: _hex64(result['handle']));
}

SharedSpendError _error(String id, Object? value) {
  if (value is! Map) throw const FormatException();
  if (value.containsKey('nativeStatus')) {
    return SharedSpendError._(id, NativeFailure.fromNativeStatusReply(value));
  }
  final result = _exactMap(
    value,
    value.containsKey('diagnostic')
        ? const {'code', 'diagnostic'}
        : const {'code'},
  );
  final code = result['code'];
  if (code is! String || !_stableErrorCodes.contains(code)) {
    throw const FormatException();
  }
  final diagnostic = result.containsKey('diagnostic')
      ? NativeSupportDiagnostic.fromNative(result['diagnostic'])
      : null;
  return SharedSpendError._(
    id,
    CustodyFault.fromCode('vault_$code', diagnostic: diagnostic) ??
        NativeFailure(code, diagnostic: diagnostic),
  );
}

SharedSpendCleanupDelayed _cleanupDelayed(String id, Object? value) {
  if (value is! Map || value.isNotEmpty) throw const FormatException();
  return SharedSpendCleanupDelayed._(id);
}

SharedSpendRevoked _revoked(String id, Object? value) {
  // Android revokes without a cause. iOS distinguishes active capture.
  if (value is Map && value.isEmpty) {
    return SharedSpendRevoked._(id, SharedSpendRevocationCause.other);
  }
  final result = _exactMap(value, const {'cause'});
  return SharedSpendRevoked._(id, switch (result['cause']) {
    'capture' => SharedSpendRevocationCause.capture,
    'other' => SharedSpendRevocationCause.other,
    _ => throw const FormatException(),
  });
}

SharedSpendResponse _response(String id, Object? value) {
  // This receipt has no purpose. The controller must match it
  // to the immutable family-bounded review before publishing any frame source.
  final reply = _exactMap(value, const {
    'version',
    'id',
    'phase',
    'displayId',
    'canonicalBytes',
    'frameCount',
    'coarserFrameCounts',
    'repairFrameCount',
  });
  final canonicalBytes = reply['canonicalBytes'];
  final frameCount = reply['frameCount'];
  final rawCoarser = reply['coarserFrameCounts'];
  final repair = reply['repairFrameCount'];
  if (reply['version'] is! int ||
      reply['version'] != 1 ||
      reply['id'] != id ||
      reply['phase'] != 'response' ||
      canonicalBytes is! int ||
      canonicalBytes < 1 ||
      canonicalBytes > ResponseLimits.maximumResponseBytes ||
      frameCount is! int ||
      frameCount < 1 ||
      frameCount > ResponseLimits.maximumFrames) {
    throw const FormatException();
  }
  // One coarser frame carries one shard instead of two. Both cycles
  // include matching parity slots except a one-frame primary.
  final coarse = frameCount * 2;
  // Key Switch can omit the coarser cycle even when it would fit. Match
  // that exception to the frozen purpose before exposing the frame source.
  if (rawCoarser is! List ||
      rawCoarser.length > 1 ||
      (rawCoarser.isNotEmpty &&
          (coarse > ResponseLimits.maximumCycleFrames ||
              rawCoarser.single is! int ||
              rawCoarser.single != coarse)) ||
      repair is! int ||
      repair != (frameCount == 1 ? 0 : frameCount) ||
      frameCount + repair + (rawCoarser.isNotEmpty ? 2 * coarse : 0) >
          ResponseLimits.maximumResponseSlots) {
    throw const FormatException();
  }
  return SharedSpendResponse._(
    id: id,
    displayId: _hex64(reply['displayId']),
    canonicalBytes: canonicalBytes,
    frameCount: frameCount,
    coarserFrameCounts: List<int>.unmodifiable(rawCoarser),
    repairFrameCount: repair,
  );
}

void _throwMethodError(Object? value, String id) {
  if (value is! Map || value['phase'] != 'error') return;
  final event = SharedSpendEvent.fromNative(value);
  if (event is! SharedSpendError || event.id != id) {
    throw const NativeFailure('invalid_shared_spend_response');
  }
  throw event.failure;
}

Map<String, dynamic> _reply(
  Object? value,
  Set<String> keys,
  String code, {
  Set<String> optional = const {},
}) {
  try {
    return _exactMap(value, keys, optional: optional);
  } catch (_) {
    throw NativeFailure(code);
  }
}

Map<String, dynamic> _exactMap(
  Object? value,
  Set<String> keys, {
  Set<String> optional = const {},
}) {
  if (value is! Map ||
      !keys.every(value.containsKey) ||
      value.keys.any(
        (key) =>
            key is! String || (!keys.contains(key) && !optional.contains(key)),
      )) {
    throw const FormatException();
  }
  return Map<String, dynamic>.from(value);
}

void _requireId(String id, String code) {
  if (!isPrivateOperationId(id)) throw NativeFailure(code);
}

String _requireHex(Object? value, String code) {
  try {
    return _hex64(value);
  } catch (_) {
    throw NativeFailure(code);
  }
}

String _hex64(Object? value) {
  if (!isPrivateOperationId(value)) throw const FormatException();
  return value as String;
}

String? _platformErrorCode(String value) {
  if (value == 'unsupported_request' ||
      value == 'unsupported_version' ||
      value == 'one_time_address_verification_disabled') {
    return value;
  }
  if (!value.startsWith('vault_')) return null;
  final code = value.substring('vault_'.length);
  return _stableErrorCodes.contains(code) ? code : null;
}
