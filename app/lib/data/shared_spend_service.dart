import 'dart:convert';

import 'package:flutter/services.dart';

import 'custody_fault.dart';
import 'linked_tex_review.dart';
import 'native_service.dart';
import 'native_signing_round_review.dart';
import 'native_spend_review.dart';
import 'privacy_events.dart';
import 'qr_frame.dart';
import 'spend_review.dart';
import 'transparent_operation_review.dart';

const _maximumReviewJsonBytes = 128 * 1024;
// Ordinary native phases grant at most 300s. Linked TEX keeps one 120s native
// lifetime across review, authorization and response. A future QR budget needs
// a new frozen contract rather than silently widening this parser.
const _maximumRemainingMs = 300000;
const _bindingKeys = {
  'handle',
  'requestId',
  'requestDigest',
  'accountCommitment',
  'reviewHash',
  'effectHash',
  'shieldedSighash',
};
const _linkedTexBindingKeys = {
  'profile',
  'handle',
  'linkedDigest',
  'reviewHash',
};
const _transparentOperationBindingKeys = {
  'profile',
  'handle',
  'operationDigest',
  'reviewHash',
};
const _stableErrorCodes = {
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
  'adoption_required',
  'adoption_incomplete',
  'adoption_uncertain',
  'adoption_not_required',
  'storage',
  'native',
  'camera_permission',
  'network_mismatch',
  'resource_limit',
  'unsupported_address',
};

sealed class SharedRequestBinding {
  const SharedRequestBinding();

  String get handle;
  String get reviewHash;
  Map<String, String> toChannelValue();
}

final class SharedSpendBinding extends SharedRequestBinding {
  factory SharedSpendBinding.fromNative(Object? value) {
    try {
      final map = _exactMap(value, _bindingKeys);
      final handle = _hex64(map['handle']);
      final requestId = _hex64(map['requestId']);
      final requestDigest = _hex64(map['requestDigest']);
      final accountCommitment = _hex64(map['accountCommitment']);
      final reviewHash = _hex64(map['reviewHash']);
      final effectHash = _hex64(map['effectHash']);
      final shieldedSighash = _hex64(map['shieldedSighash']);
      return SharedSpendBinding._(
        handle: handle,
        requestId: requestId,
        requestDigest: requestDigest,
        accountCommitment: accountCommitment,
        reviewHash: reviewHash,
        effectHash: effectHash,
        shieldedSighash: shieldedSighash,
        identity: NativeSpendReviewIdentity(
          requestId: _decodeHex(requestId),
          requestDigest: _decodeHex(requestDigest),
          accountCommitment: _decodeHex(accountCommitment),
          reviewHash: _decodeHex(reviewHash),
          effectHash: _decodeHex(effectHash),
          shieldedSighash: _decodeHex(shieldedSighash),
        ),
      );
    } catch (_) {
      throw const NativeFailure('invalid_shared_spend_binding');
    }
  }

  const SharedSpendBinding._({
    required this.handle,
    required this.requestId,
    required this.requestDigest,
    required this.accountCommitment,
    required this.reviewHash,
    required this.effectHash,
    required this.shieldedSighash,
    required this.identity,
  });

  @override
  final String handle;
  final String requestId;
  final String requestDigest;
  final String accountCommitment;
  @override
  final String reviewHash;
  final String effectHash;
  final String shieldedSighash;
  final NativeSpendReviewIdentity identity;

  @override
  Map<String, String> toChannelValue() => {
    'handle': handle,
    'requestId': requestId,
    'requestDigest': requestDigest,
    'accountCommitment': accountCommitment,
    'reviewHash': reviewHash,
    'effectHash': effectHash,
    'shieldedSighash': shieldedSighash,
  };
}

final class SharedRoundBinding extends SharedRequestBinding {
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

final class SharedLinkedTexBinding extends SharedRequestBinding {
  factory SharedLinkedTexBinding.fromNative(Object? value) {
    try {
      final map = _exactMap(value, _linkedTexBindingKeys);
      if (map['profile'] != LinkedTexReview.profileName) {
        throw const FormatException();
      }
      return SharedLinkedTexBinding._(
        handle: _hex64(map['handle']),
        linkedDigest: _hex64(map['linkedDigest']),
        reviewHash: _hex64(map['reviewHash']),
      );
    } catch (_) {
      throw const NativeFailure('invalid_shared_linked_tex_binding');
    }
  }

  const SharedLinkedTexBinding._({
    required this.handle,
    required this.linkedDigest,
    required this.reviewHash,
  });

  @override
  final String handle;
  final String linkedDigest;
  @override
  final String reviewHash;

  @override
  Map<String, String> toChannelValue() => {
    'profile': LinkedTexReview.profileName,
    'handle': handle,
    'linkedDigest': linkedDigest,
    'reviewHash': reviewHash,
  };
}

final class SharedTransparentOperationBinding extends SharedRequestBinding {
  factory SharedTransparentOperationBinding.fromNative(Object? value) {
    try {
      final map = _exactMap(value, _transparentOperationBindingKeys);
      if (map['profile'] != TransparentOperationReview.profileName) {
        throw const FormatException();
      }
      return SharedTransparentOperationBinding._(
        handle: _hex64(map['handle']),
        operationDigest: _hex64(map['operationDigest']),
        reviewHash: _hex64(map['reviewHash']),
      );
    } catch (_) {
      throw const NativeFailure('invalid_shared_transparent_operation_binding');
    }
  }

  const SharedTransparentOperationBinding._({
    required this.handle,
    required this.operationDigest,
    required this.reviewHash,
  });

  @override
  final String handle;
  final String operationDigest;
  @override
  final String reviewHash;

  @override
  Map<String, String> toChannelValue() => {
    'profile': TransparentOperationReview.profileName,
    'handle': handle,
    'operationDigest': operationDigest,
    'reviewHash': reviewHash,
  };
}

final class SharedSpendScanSession {
  const SharedSpendScanSession._({
    required this.id,
    required this.handle,
    required this.remainingMs,
  });
  final String id;
  final String handle;
  final int remainingMs;
}

final class SharedSpendResponse {
  const SharedSpendResponse._({
    required this.id,
    required this.displayId,
    required this.frameCount,
    required this.remainingMs,
  });
  final String id;
  final String displayId;
  final int frameCount;
  final int remainingMs;
}

final class SharedSpendResponseFrame {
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
  const SharedRoundReviewed(this.ready);
  final SharedRoundReviewReady ready;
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
        'review' => _reviewReady(id, result),
        'revoked' => _revoked(id, result),
        'error' => _error(id, result),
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
    required this.remainingMs,
  });
  final int uniqueFragments;
  final int expectedFragments;
  final int remainingMs;
}

final class SharedSpendScanReady extends SharedSpendEvent {
  const SharedSpendScanReady._(
    super.id, {
    required this.handle,
    required this.remainingMs,
  });
  final String handle;
  final int remainingMs;
}

sealed class SharedReviewReady extends SharedSpendEvent {
  const SharedReviewReady(super.id);

  SharedRequestBinding get binding;
  int get remainingMs;
  SpendNetwork get network;
  String get accountCommitmentHex;
}

final class SharedSpendReviewReady extends SharedReviewReady {
  const SharedSpendReviewReady._(
    super.id, {
    required this.binding,
    required this.review,
    required this.remainingMs,
  });
  @override
  final SharedSpendBinding binding;
  final NativeSpendReview review;
  @override
  final int remainingMs;

  @override
  SpendNetwork get network => review.review.network;

  @override
  String get accountCommitmentHex => binding.accountCommitment;
}

final class SharedRoundReviewReady extends SharedReviewReady {
  const SharedRoundReviewReady._(
    super.id, {
    required this.binding,
    required this.review,
    required this.remainingMs,
  });

  @override
  final SharedRoundBinding binding;
  final NativeSigningRoundReview review;
  @override
  final int remainingMs;

  @override
  SpendNetwork get network => review.network;

  @override
  String get accountCommitmentHex => review.accountCommitmentHex;
}

final class SharedLinkedTexReviewReady extends SharedReviewReady {
  const SharedLinkedTexReviewReady._(
    super.id, {
    required this.binding,
    required this.review,
    required this.remainingMs,
  });

  @override
  final SharedLinkedTexBinding binding;
  final LinkedTexReview review;
  @override
  final int remainingMs;

  @override
  SpendNetwork get network => review.network;

  @override
  String get accountCommitmentHex => review.accountCommitmentHex;
}

final class SharedTransparentOperationReviewReady extends SharedReviewReady {
  const SharedTransparentOperationReviewReady._(
    super.id, {
    required this.binding,
    required this.review,
    required this.remainingMs,
  });

  @override
  final SharedTransparentOperationBinding binding;
  final TransparentOperationReview review;
  @override
  final int remainingMs;

  @override
  SpendNetwork get network => review.network;

  @override
  String get accountCommitmentHex => review.accountCommitmentHex;
}

final class SharedSpendRevoked extends SharedSpendEvent {
  const SharedSpendRevoked._(super.id);
}

final class SharedSpendError extends SharedSpendEvent {
  const SharedSpendError._(super.id, this.failure);
  final NativeFailure failure;
  String get code => failure.code;
}

abstract interface class SharedSpendService {
  Stream<SharedSpendEvent> get events;
  Future<SharedSpendScanSession> start(String id);
  Future<SharedRoundScanOutcome?> acknowledgeRoundScanHidden(
    String id,
    String handle,
  );
  Future<SharedSpendResponse> finish(String id, SharedRequestBinding binding);
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  );
  Future<void> cancel(String id, {String? handle});
  Future<void> acknowledgeHidden(String id, {String? displayId});
  Future<void> concealResponse(String id, String displayId);
  Future<SharedSpendResponse> redisplayResponse(String id);
  Future<bool> cancelReview(String id, SharedRoundBinding binding);
  Future<void> terminate(String id);
}

final class PlatformSharedSpendService implements SharedSpendService {
  PlatformSharedSpendService()
    : _privacy = PlatformPrivacyEvents.instance,
      _channel = const MethodChannel('com.chainapsis.seal/native');

  final PlatformPrivacyEvents _privacy;
  final MethodChannel _channel;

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
      'remainingMs',
    }, 'invalid_shared_spend_session');
    if (reply['version'] is! int ||
        reply['version'] != 1 ||
        reply['id'] != id ||
        reply['phase'] != 'scanning') {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    return SharedSpendScanSession._(
      id: id,
      handle: _requireHex(reply['handle'], 'invalid_shared_spend_session'),
      remainingMs: _requireRemaining(
        reply['remainingMs'],
        'invalid_shared_spend_session',
      ),
    );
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
    switch (value['outcome']) {
      case 'reviewed':
        final fields = _reply(value, const {
          'version',
          'id',
          'outcome',
          'phase',
          'ownerId',
          'reviewId',
          'binding',
          'review',
          'remainingMs',
        }, 'shared_spend_cleanup');
        if (fields['phase'] != 'reviewing') {
          throw const NativeFailure('shared_spend_cleanup');
        }
        final binding = SharedRoundBinding._(
          reviewId: _hex64(fields['reviewId']),
          reviewBinding: _hex64(fields['binding']),
        );
        return SharedRoundReviewed(
          SharedRoundReviewReady._(
            _hex64(fields['ownerId']),
            binding: binding,
            review: NativeSigningRoundReview.fromNative(
              fields['review'],
              expectedBinding: binding.reviewBinding,
            ),
            remainingMs: _remaining(fields['remainingMs']),
          ),
        );
      case 'replay':
        final fields = _reply(value, const {
          'version',
          'id',
          'outcome',
          'phase',
          'ownerId',
          'displayId',
          'frameCount',
          'remainingMs',
        }, 'shared_spend_cleanup');
        if (fields['phase'] != 'response') {
          throw const NativeFailure('shared_spend_cleanup');
        }
        final ownerId = _hex64(fields['ownerId']);
        final response = Map<String, dynamic>.of(fields)
          ..remove('outcome')
          ..remove('ownerId')
          ..['id'] = ownerId;
        return SharedRoundReplay(_response(ownerId, response));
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
    final value = await _invoke('finishSharedSpend', {
      'version': 1,
      'id': id,
      if (binding is SharedRoundBinding)
        ...binding.toChannelValue()
      else
        'binding': binding.toChannelValue(),
    });
    _throwMethodError(value, id);
    final reply = _reply(value, const {
      'version',
      'id',
      'phase',
      'displayId',
      'frameCount',
      'remainingMs',
    }, 'invalid_shared_spend_response');
    final frameCount = reply['frameCount'];
    const maximumFrames = 12;
    if (reply['version'] is! int ||
        reply['version'] != 1 ||
        reply['id'] != id ||
        reply['phase'] != 'response' ||
        frameCount is! int ||
        frameCount < 1 ||
        frameCount > maximumFrames) {
      throw const NativeFailure('invalid_shared_spend_response');
    }
    return SharedSpendResponse._(
      id: id,
      displayId: _requireHex(
        reply['displayId'],
        'invalid_shared_spend_response',
      ),
      frameCount: frameCount,
      remainingMs: _requireRemaining(
        reply['remainingMs'],
        'invalid_shared_spend_response',
      ),
    );
  }

  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) async {
    _requireId(id, 'invalid_shared_spend_frame');
    if (response.id != id || index < 0 || index >= response.frameCount) {
      throw const NativeFailure('invalid_shared_spend_frame');
    }
    final value = await _invoke('sharedSpendResponseFrame', {
      'version': 1,
      'id': id,
      'displayId': response.displayId,
      'index': index,
    });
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
        reply['count'] != response.frameCount) {
      throw const NativeFailure('invalid_shared_spend_frame');
    }
    try {
      return SharedSpendResponseFrame._(
        id: id,
        displayId: response.displayId,
        index: index,
        count: response.frameCount,
        frame: QrFrame.fromNative({
          'size': reply['size'],
          'modules': reply['modules'],
        }),
      );
    } catch (_) {
      throw const NativeFailure('invalid_shared_spend_frame');
    }
  }

  @override
  Future<void> cancel(String id, {String? handle}) async {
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
    }, 'shared_spend_cleanup');
    if (reply['version'] != 1 ||
        reply['id'] != id ||
        !const {'revoked', 'absent'}.contains(reply['status'])) {
      throw const NativeFailure('shared_spend_cleanup');
    }
  }

  @override
  Future<void> acknowledgeHidden(String id, {String? displayId}) async {
    if (displayId != null && !isPrivateOperationId(displayId)) {
      throw const NativeFailure('shared_spend_cleanup');
    }
    await _close(
      'acknowledgeSharedSpendHidden',
      id,
      displayId: displayId,
      statuses: const {'closed', 'absent'},
      includeDisplay: true,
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
    return _response(id, value);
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

  Future<Map<dynamic, dynamic>?> _invoke(
    String method,
    Map<String, dynamic> arguments,
  ) async {
    try {
      return await _channel.invokeMethod<Map<dynamic, dynamic>>(
        method,
        arguments,
      );
    } on PlatformException catch (failure) {
      final custody = CustodyFault.fromCode(failure.code);
      if (custody != null) throw custody;
      final code = _platformErrorCode(failure.code);
      throw NativeFailure(code ?? 'shared_spend_unavailable');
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
    'remainingMs',
  });
  final unique = result['uniqueFragments'];
  final expected = result['expectedFragments'];
  if (unique is! int ||
      unique < 1 ||
      unique > 256 ||
      expected is! int ||
      expected < 1 ||
      expected > 128) {
    throw const FormatException();
  }
  return SharedSpendScanProgress._(
    id,
    uniqueFragments: unique,
    expectedFragments: expected,
    remainingMs: _remaining(result['remainingMs']),
  );
}

SharedSpendScanReady _scanReady(String id, Object? value) {
  final result = _exactMap(value, const {'handle', 'remainingMs'});
  return SharedSpendScanReady._(
    id,
    handle: _hex64(result['handle']),
    remainingMs: _remaining(result['remainingMs']),
  );
}

SharedReviewReady _reviewReady(String id, Object? value) {
  if (value is! Map) throw const FormatException();
  final profile = value['profile'];
  final result = switch (profile) {
    LinkedTexReview.profileName || TransparentOperationReview.profileName =>
      _exactMap(value, const {'profile', 'binding', 'review', 'remainingMs'}),
    null => _exactMap(value, const {'binding', 'review', 'remainingMs'}),
    _ => throw const FormatException(),
  };
  final source = jsonEncode(result['review']);
  if (utf8.encode(source).length > _maximumReviewJsonBytes) {
    throw const FormatException();
  }
  if (profile == LinkedTexReview.profileName) {
    final binding = SharedLinkedTexBinding.fromNative(result['binding']);
    return SharedLinkedTexReviewReady._(
      id,
      binding: binding,
      review: LinkedTexReview.fromNative(result['review']),
      remainingMs: _remaining(result['remainingMs']),
    );
  }
  if (profile == TransparentOperationReview.profileName) {
    final binding = SharedTransparentOperationBinding.fromNative(
      result['binding'],
    );
    return SharedTransparentOperationReviewReady._(
      id,
      binding: binding,
      review: TransparentOperationReview.fromNative(result['review']),
      remainingMs: _remaining(result['remainingMs']),
    );
  }
  final binding = SharedSpendBinding.fromNative(result['binding']);
  return SharedSpendReviewReady._(
    id,
    binding: binding,
    review: NativeSpendReview.decodeJson(source, identity: binding.identity),
    remainingMs: _remaining(result['remainingMs']),
  );
}

SharedSpendError _error(String id, Object? value) {
  final result = _exactMap(value, const {'code'});
  final code = result['code'];
  if (code is! String || !_stableErrorCodes.contains(code)) {
    throw const FormatException();
  }
  return SharedSpendError._(
    id,
    CustodyFault.fromCode('vault_$code') ?? NativeFailure(code),
  );
}

SharedSpendRevoked _revoked(String id, Object? value) {
  _exactMap(value, const <String>{});
  return SharedSpendRevoked._(id);
}

SharedSpendResponse _response(String id, Object? value) {
  final reply = _exactMap(value, const {
    'version',
    'id',
    'phase',
    'displayId',
    'frameCount',
    'remainingMs',
  });
  final frameCount = reply['frameCount'];
  if (reply['version'] != 1 ||
      reply['id'] != id ||
      reply['phase'] != 'response' ||
      frameCount is! int ||
      frameCount < 1 ||
      frameCount > 12) {
    throw const FormatException();
  }
  return SharedSpendResponse._(
    id: id,
    displayId: _hex64(reply['displayId']),
    frameCount: frameCount,
    remainingMs: _remaining(reply['remainingMs']),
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

Map<String, dynamic> _reply(Object? value, Set<String> keys, String code) {
  try {
    return _exactMap(value, keys);
  } catch (_) {
    throw NativeFailure(code);
  }
}

Map<String, dynamic> _exactMap(Object? value, Set<String> keys) {
  if (value is! Map ||
      value.length != keys.length ||
      value.keys.any((key) => key is! String || !keys.contains(key))) {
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

int _requireRemaining(Object? value, String code) {
  try {
    return _remaining(value);
  } catch (_) {
    throw NativeFailure(code);
  }
}

String _hex64(Object? value) {
  if (!isPrivateOperationId(value)) throw const FormatException();
  return value as String;
}

List<int> _decodeHex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

int _remaining(Object? value) {
  if (value is! int || value <= 0 || value > _maximumRemainingMs) {
    throw const FormatException();
  }
  return value;
}

String? _platformErrorCode(String value) {
  if (!value.startsWith('vault_')) return null;
  final code = value.substring('vault_'.length);
  return _stableErrorCodes.contains(code) ? code : null;
}
