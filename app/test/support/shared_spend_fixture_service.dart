import 'wallet_context_fixture.dart';
import 'account_display_native_fake.dart';
import 'credential_terminal_fixture.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

const sharedSpendFixtureHandle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const sharedSpendFixtureDisplayId =
    '1212121212121212121212121212121212121212121212121212121212121212';

/// Test service whose successful values still pass through the production
/// platform decoder. Hooks can replace individual calls with pending or typed
/// failures without adding test constructors to the production model types.
final class RecordingSharedSpendService implements SigningRoundClient {
  RecordingSharedSpendService({
    Map<String, dynamic>? review,
    this.canonicalRound = false,
    this.roundOwnerId,
    this.roundReviewBuilder,
    this.replayAfterFirstReview = false,
  }) : _platform = PlatformSigningRoundClient(
         selectedContext: fixtureWalletContext,
         credentialOperations: const TerminalCredentialRunner(),
       ),
       _review =
           review ??
           jsonDecode(
             File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
           ) as Map<String, dynamic>;

  static const _channel = MethodChannel('com.keplr.vizor.vault/native');
  final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final PlatformSigningRoundClient _platform;

  @override
  void prepareAdoptedSession(SharedSpendScanSession session) {
    _signingRoundById[session.id] = session.signingRound;
    _platform.prepareAdoptedSession(session);
  }

  final Map<String, dynamic> _review;
  final bool canonicalRound;
  Object? Function(String method, Object? reply)? transformReply;
  Map<String, dynamic>? roundReviewOverride;
  final _reviewSignals = <String, Completer<SharedRoundScanOutcome>>{};
  final String? roundOwnerId;
  final Map<String, dynamic> Function(String id)? roundReviewBuilder;
  final bool replayAfterFirstReview;
  final _events = StreamController<SharedSpendEvent>.broadcast(sync: true);

  final starts = <String>[];
  final scanAcknowledgements = <String>[];
  final roundScanAcknowledgements = <String>[];
  final approvals = <String>[];
  final approvalBindings = <SharedRequestBinding>[];
  final frameRequests = <({String id, String displayId, int index})>[];
  final cancellations = <String>[];
  final cancelCalls = <({String id, String? handle})>[];
  final concealedResponses = <({String id, String displayId})>[];
  final cancelledReviews = <({String id, SharedRoundBinding binding})>[];
  final redisplays = <String>[];
  final redisplayModes = <bool>[];
  final terminated = <String>[];
  final channelCalls = <MethodCall>[];
  final _signingRoundById = <String, bool>{};
  final _responseFrameCounts = <String, int>{};

  /// An existing public raster for layout captures, not a wire-response claim.
  Map<String, dynamic>? presentationFrame;

  Future<SharedSpendScanSession> Function(String id)? onStart;
  Future<void> Function(String id)? onScanAcknowledge;
  Future<SharedSpendResponse> Function(String id, SharedRequestBinding binding)?
  onFinish;
  Future<SharedSpendResponseFrame> Function(
    String id,
    SharedSpendResponse response,
    int index,
  )?
  onResponseFrame;
  Future<void> Function(String id)? onCancel;
  Future<void> Function(String id)? onNativeCleanup;
  Future<SharedSpendResponse> Function(String id, bool signingRound)?
  onRedisplay;
  Future<void> Function(String id)? onTerminate;
  int displayLookupCalls = 0;
  Future<Object?> Function()? onDisplayLookup;

  @override
  Stream<SharedSpendEvent> get events => _events.stream;

  void installChannel() {
    mockWalletMethods(_messenger, _channel, _handleChannelCall);
  }

  Future<void> dispose() async {
    mockWalletMethods(_messenger, _channel, null);
    await _events.close();
  }

  @override
  Future<SharedSpendScanSession> start(String id) async {
    starts.add(id);
    return onStart == null ? await _platform.start(id) : await onStart!(id);
  }

  @override
  Future<SharedRoundScanOutcome> acknowledgeRoundScanHidden(
    String id,
    String handle,
  ) async {
    roundScanAcknowledgements.add(id);
    if (!_signingRoundById.containsKey(id) && !canonicalRound) {
      if (onScanAcknowledge != null) await onScanAcknowledge!(id);
      return _reviewSignals
          .putIfAbsent(id, Completer<SharedRoundScanOutcome>.new)
          .future;
    }
    if (onScanAcknowledge != null) await onScanAcknowledge!(id);
    return _platform.acknowledgeRoundScanHidden(id, handle);
  }

  @override
  Future<SharedSpendResponse> finish(
    String id,
    SharedRequestBinding binding,
  ) async {
    approvals.add(id);
    approvalBindings.add(binding);
    return onFinish == null
        ? await _platform.finish(id, binding)
        : await onFinish!(id, binding);
  }

  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) async {
    frameRequests.add((id: id, displayId: response.displayId, index: index));
    return onResponseFrame == null
        ? await _platform.responseFrame(id, response, index)
        : await onResponseFrame!(id, response, index);
  }

  @override
  Future<SigningScanCancelOutcome> cancel(String id, {String? handle}) async {
    _recordCancel(id, handle: handle);
    if (onNativeCleanup != null) await onNativeCleanup!(id);
    if (onCancel != null) {
      await onCancel!(id);
    }
    return _platform.cancel(id, handle: handle);
  }

  void _recordCancel(String id, {String? handle}) {
    cancellations.add(id);
    cancelCalls.add((id: id, handle: handle));
  }

  @override
  Future<void> concealResponse(String id, String displayId) async {
    concealedResponses.add((id: id, displayId: displayId));
    await _platform.concealResponse(id, displayId);
  }

  @override
  Future<SharedSpendResponse> redisplayResponse(
    String id, {
    required bool signingRound,
  }) async {
    redisplays.add(id);
    redisplayModes.add(signingRound);
    return onRedisplay == null
        ? _platform.redisplayResponse(id, signingRound: signingRound)
        : onRedisplay!(id, signingRound);
  }

  @override
  Future<bool> cancelReview(String id, SharedRoundBinding binding) async {
    cancelledReviews.add((id: id, binding: binding));
    if (onNativeCleanup != null) await onNativeCleanup!(id);
    return _platform.cancelReview(id, binding);
  }

  @override
  Future<void> terminate(String id) async {
    terminated.add(id);
    if (onTerminate != null) {
      await onTerminate!(id);
    } else {
      await _platform.terminate(id);
    }
  }

  /// Decodes a successful fixture without recording a controller call. This is
  /// useful for completing a hook-controlled Future with an opaque model.
  Future<SharedSpendScanSession> session(String id) => _platform.start(id);

  /// Decodes a successful fixture without recording a controller call.
  Future<SharedSpendResponse> response(
    String id,
    SharedRequestBinding binding,
  ) => _platform.finish(id, binding);

  Map<String, dynamic> roundReview(String id) => _roundReview(id);

  Map<String, dynamic> adoptedReviewReply(String id) {
    final review = _roundReview(id);
    final owner = roundOwnerId ?? id;
    _responseFrameCounts[owner] =
        (review['projected_response_geometry'] as Map)['fragment_count'] as int;
    return {
      'version': 1,
      'outcome': 'reviewed',
      'id': id,
      'phase': 'reviewing',
      'ownerId': owner,
      'reviewId': sharedSpendFixtureHandle,
      'binding': review['review_binding'],
      'review': review,
    };
  }

  int reviewedFrameCount(String ownerId) => _responseFrameCounts[ownerId]!;

  Future<SharedRoundBinding> binding(String id) async {
    await _platform.start(id);
    final result = await _platform.acknowledgeRoundScanHidden(
      id,
      sharedSpendFixtureHandle,
    );
    return (result as SharedRoundReviewed).ready.binding;
  }

  Map<String, dynamic> defaultRoundReview(String id) => _defaultRoundReview(id);

  Map<String, dynamic> votingRoundReview(String id, {int memberCount = 2}) =>
      _votingRoundReview(id, memberCount: memberCount);

  void emitProgress(
    String id, {
    int uniqueFragments = 1,
    int expectedFragments = 2,
  }) => _emit(id, 'scanProgress', {
    'uniqueFragments': uniqueFragments,
    'expectedFragments': expectedFragments,
  });

  void emitScanReady(String id, {String handle = sharedSpendFixtureHandle}) =>
      _emit(id, 'scanReady', {'handle': handle});

  Future<void> emitReview(String id) async {
    final signal = _reviewSignals.putIfAbsent(
      id,
      Completer<SharedRoundScanOutcome>.new,
    );
    if (!signal.isCompleted) {
      signal.complete(
        SharedRoundReviewed(
          SharedRoundReviewReady.fromNativeReply(adoptedReviewReply(id), id),
        ),
      );
    }
    await Future<void>.value();
    await Future<void>.value();
  }

  void emitRevoked(String id) => _emit(id, 'revoked', <String, dynamic>{});

  void emitError(String id, String code) =>
      _emit(id, 'error', <String, dynamic>{'code': code});

  void emitNativeError(String id, int status) =>
      _emit(id, 'error', <String, dynamic>{'nativeStatus': status});

  void _emit(String id, String phase, Map<String, dynamic> result) {
    _events.add(
      SharedSpendEvent.fromNative({
        'version': 1,
        'kind': 'sharedSpend',
        'id': id,
        'phase': phase,
        'result': result,
      }),
    );
  }

  Future<Object?> _handleChannelCall(MethodCall call) async {
    if (call.method == 'selectedWalletDisplayIdentity') {
      displayLookupCalls++;
      if (onDisplayLookup != null) return await onDisplayLookup!();
    }
    final display = accountDisplayNativeReply(call);
    if (display != null) return display;
    channelCalls.add(call);
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    final id = arguments['id'] as String;
    final reply = switch (call.method) {
      'startSigningScan' => {
        'version': 1,
        'id': id,
        'handle': sharedSpendFixtureHandle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
      },
      'acknowledgeSigningScanHidden' =>
        replayAfterFirstReview && roundScanAcknowledgements.length > 1
            ? {
                'version': 1,
                'outcome': 'replay',
                'id': id,
                'phase': 'response',
                'ownerId': roundOwnerId ?? id,
                'displayId': sharedSpendFixtureDisplayId,
                'frameCount': _responseFrameCounts[roundOwnerId ?? id] ?? 2,
                'coarserFrameCounts': <int>[],
                'repairFrameCount': 0,
              }
            : adoptedReviewReply(id),
      'finishSharedSpend' => {
        'version': 1,
        'id': id,
        'phase': 'response',
        'displayId': sharedSpendFixtureDisplayId,
        'frameCount': _responseFrameCounts[id] ?? 2,
        'coarserFrameCounts': <int>[],
        'repairFrameCount': 0,
      },
      'sharedSpendResponseFrame' => {
        'version': 1,
        'id': id,
        'displayId': arguments['displayId'],
        'index': arguments['index'],
        'count': _responseFrameCounts[id] ?? 2,
        'size': presentationFrame?['size'] ?? 21,
        'modules': Uint8List.fromList(
          (presentationFrame?['modules'] as String? ?? '0' * (21 * 21))
              .codeUnits,
        ),
      },
      'cancelSigningScan' => {
        'version': 1,
        'id': id,
        'status': 'revoked',
        'retained': false,
      },
      'acknowledgeSharedSpendHidden' => throw PlatformException(
        code: 'unimplemented',
      ),
      'concealSharedSpendResponse' => {
        'version': 1,
        'id': id,
        'status': 'hidden',
      },
      'redisplaySharedSpendResponse' => {
        'version': 1,
        'id': id,
        'phase': 'response',
        'displayId': sharedSpendFixtureDisplayId,
        'frameCount': _responseFrameCounts[id] ?? 2,
        'coarserFrameCounts': <int>[],
        'repairFrameCount': 0,
      },
      'cancelSharedSpendReview' => {
        'version': 1,
        'id': id,
        'status': 'cancelled',
        'retained': false,
      },
      'terminateSigningOperation' => {
        'version': 1,
        'id': id,
        'status': 'closed',
      },
      _ => throw StateError('Unexpected shared spend method ${call.method}'),
    };
    final value = transformReply == null
        ? reply
        : transformReply!(call.method, reply);
    return call.method == 'finishSharedSpend'
        ? terminalCredentialReply(call, value)
        : value;
  }

  Map<String, dynamic> _roundReview(String id) =>
      roundReviewOverride ??
      roundReviewBuilder?.call(id) ??
      _defaultRoundReview(id);

  Map<String, dynamic> _defaultRoundReview(String id) =>
      signingRoundReviewFixture(id, _review);

  Map<String, dynamic> _votingRoundReview(
    String id, {
    required int memberCount,
  }) {
    final roundId = '71' * 32;
    final account = '23' * 32;
    final receiver = '45' * 43;
    final address = 'utest1${'q' * 80}';
    final members = [
      for (var index = 0; index < memberCount; index++)
        {
          'ordinal': index,
          'review': {
            'schema_version': 2,
            'request_id': (index == 0 ? '81' : '82') * 32,
            'request_digest': (index == 0 ? '83' : '84') * 32,
            'review_hash': (index == 0 ? '85' : '86') * 32,
            'network': 'testnet',
            'account_commitment': account,
            'consensus_branch_id': 0xc8e71055,
            'round_id': roundId,
            'round_name': 'Community grants round 9',
            'snapshot_height': 3000000,
            'raw_amount_zat': 13000000,
            'delegated_amount_zat': ResponseLimits.votingUnitZat,
            'ballot_count': 1,
            'hotkey_address': address,
            'hotkey_receiver': receiver,
            'effect_hash': (index == 0 ? '87' : '88') * 32,
            'shielded_sighash': (index == 0 ? '89' : '8a') * 32,
            'context_digest': (index == 0 ? '8b' : '8c') * 32,
            'required_signatures': [
              {'pool': 'ironwood', 'action_index': 0},
            ],
          },
        },
    ];
    return {
      'schema_version': 1,
      'profile': 'signing_request',
      'purpose': 'voting_delegation',
      'operation_id': id,
      'request_digest': '34' * 32,
      'network': 'testnet',
      'account_commitment': account,
      'member_count': memberCount,
      'review_binding': sharedSpendFixtureHandle,
      'projected_response_geometry': {
        'canonical_bytes': ResponseLimits.responseFragmentBytes + 1,
        'fragment_count': 2,
        'max_qr_side': null,
        'qr_payload_bytes': null,
      },
      'content': {
        'round_id': roundId,
        'round_name': 'Community grants round 9',
        'snapshot_height': 3000000,
        'hotkey_address': address,
        'hotkey_receiver': receiver,
        'raw_amount_zat': 13000000 * memberCount,
        'delegated_amount_zat': ResponseLimits.votingUnitZat * memberCount,
        'ballot_count': memberCount,
        'members': members,
      },
    };
  }
}

Map<String, dynamic> signingRoundReviewFixture(
  String id,
  Map<String, dynamic> source, {
  int responseFrames = 2,
}) {
  // Author a synthetic current DTO from public presentation facts. This is not
  // a producer capture, a schema upgrade of a historical envelope, or proof of
  // PCZT/hash admission. Real producer tests use independentAdapterCorpus.
  final member = <String, dynamic>{
    'schema_version': 1,
    for (final key in [
      'request_id',
      'request_digest',
      'review_hash',
      'network',
      'account_commitment',
      'transaction_version',
      'consensus_branch_id',
      'expiry_height',
      'scope',
      'effect_hash',
      'shielded_sighash',
      'inputs',
      'outputs',
      'opaque_zero_outputs',
      'pool_balances',
      'fee_zat',
      'conventional_fee_zat',
      'fee_overpay_zat',
      'fee_above_standard',
      'change_index_unusual',
      'external_payment_zat',
      'external_debit_zat',
      'required_signatures',
      'action_counts',
      'resource_usage',
    ])
      key: source[key],
    'transparent_inputs': source['transparent_inputs'] ?? <Object>[],
  };
  final pools = <Map<String, dynamic>>[];
  for (final value in source['pool_balances'] as List) {
    final balance = Map<String, dynamic>.from(value as Map);
    final pool = balance['pool'] as String;
    final external = (source['outputs'] as List)
        .map((value) => Map<String, dynamic>.from(value as Map))
        .where(
          (output) =>
              output['pool'] == pool && output['role'] == 'external_payment',
        )
        .fold<int>(0, (sum, output) => sum + output['amount_zat'] as int);
    pools.add({
      'pool': pool,
      'input_zat': balance['input_zat'],
      'owned_output_zat': (balance['output_zat'] as int) - external,
      'external_output_zat': external,
      'net_zat':
          ((balance['input_zat'] as int) -
                  ((balance['output_zat'] as int) - external))
              .toString(),
    });
  }
  return {
    'schema_version': 1,
    'profile': 'signing_request',
    'purpose': 'payment',
    'operation_id': id,
    'request_digest': '34' * 32,
    'network': member['network'],
    'account_commitment': member['account_commitment'],
    'member_count': 1,
    'review_binding': sharedSpendFixtureHandle,
    'projected_response_geometry': {
      'canonical_bytes':
          (responseFrames - 1) * ResponseLimits.responseFragmentBytes + 1,
      'fragment_count': responseFrames,
      'max_qr_side': null,
      'qr_payload_bytes': null,
    },
    'content': {
      'fee_zat': source['fee_zat'],
      'fee_above_standard': source['fee_above_standard'],
      'change_index_unusual': source['change_index_unusual'],
      'total_leaving_zat': source['external_debit_zat'],
      'pools': pools,
      'verified_intermediates': <Object>[],
      'members': [
        {
          'ordinal': 0,
          'change_index_unusual': source['change_index_unusual'],
          'review': member,
        },
      ],
    },
  };
}
