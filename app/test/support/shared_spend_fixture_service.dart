import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/shared_spend_service.dart';

import 'linked_tex_fixtures.dart';
import 'transparent_operation_fixtures.dart';

const sharedSpendFixtureHandle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const sharedSpendFixtureDisplayId =
    '1212121212121212121212121212121212121212121212121212121212121212';

/// Test service whose successful values still pass through the production
/// platform decoder. Hooks can replace individual calls with pending or typed
/// failures without adding test constructors to the production model types.
final class RecordingSharedSpendService implements SharedSpendService {
  RecordingSharedSpendService({Map<String, dynamic>? review})
    : _platform = PlatformSharedSpendService(),
      _review =
          review ??
          jsonDecode(
            File('test/fixtures/spend_v2_review.json').readAsStringSync(),
          ) as Map<String, dynamic>;

  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final PlatformSharedSpendService _platform;
  final Map<String, dynamic> _review;
  final _events = StreamController<SharedSpendEvent>.broadcast(sync: true);

  final starts = <String>[];
  final scanAcknowledgements = <String>[];
  final approvals = <String>[];
  final approvalBindings = <SharedRequestBinding>[];
  final frameRequests = <({String id, String displayId, int index})>[];
  final cancellations = <String>[];
  final acknowledgements = <({String id, String? displayId})>[];
  final channelCalls = <MethodCall>[];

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
  Future<void> Function(String id, String? displayId)? onAcknowledge;

  @override
  Stream<SharedSpendEvent> get events => _events.stream;

  void installChannel() {
    _messenger.setMockMethodCallHandler(_channel, _handleChannelCall);
  }

  Future<void> dispose() async {
    _messenger.setMockMethodCallHandler(_channel, null);
    await _events.close();
  }

  @override
  Future<SharedSpendScanSession> start(String id) async {
    starts.add(id);
    return onStart == null ? await _platform.start(id) : await onStart!(id);
  }

  @override
  Future<void> acknowledgeScanHidden(String id) async {
    scanAcknowledgements.add(id);
    if (onScanAcknowledge != null) {
      await onScanAcknowledge!(id);
    } else {
      await _platform.acknowledgeScanHidden(id);
    }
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
  Future<void> cancel(String id) async {
    cancellations.add(id);
    if (onCancel != null) {
      await onCancel!(id);
    } else {
      await _platform.cancel(id);
    }
  }

  @override
  Future<void> acknowledgeHidden(String id, {String? displayId}) async {
    acknowledgements.add((id: id, displayId: displayId));
    if (onAcknowledge != null) {
      await onAcknowledge!(id, displayId);
    } else {
      await _platform.acknowledgeHidden(id, displayId: displayId);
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

  void emitProgress(
    String id, {
    int uniqueFragments = 1,
    int expectedFragments = 2,
    int remainingMs = 900,
  }) => _emit(id, 'scanProgress', {
    'uniqueFragments': uniqueFragments,
    'expectedFragments': expectedFragments,
    'remainingMs': remainingMs,
  });

  void emitScanReady(String id, {int remainingMs = 2000}) => _emit(
    id,
    'scanReady',
    {'handle': sharedSpendFixtureHandle, 'remainingMs': remainingMs},
  );

  void emitReview(String id, {int remainingMs = 1500}) => _emit(id, 'review', {
    'binding': _binding(),
    'review': _review,
    'remainingMs': remainingMs,
  });

  void emitLinkedTexReview(String id, {int remainingMs = 120000}) =>
      _emit(id, 'review', linkedTexReviewResult(remainingMs: remainingMs));

  void emitTransparentOperationReview(
    String id, {
    String presentation = 'payment',
    int remainingMs = 120000,
  }) => _emit(
    id,
    'review',
    transparentOperationReviewResult(
      presentation: presentation,
      handle: sharedSpendFixtureHandle,
      remainingMs: remainingMs,
    ),
  );

  void emitRevoked(String id) => _emit(id, 'revoked', <String, dynamic>{});

  void emitError(String id, String code) =>
      _emit(id, 'error', <String, dynamic>{'code': code});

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

  Map<String, dynamic> _binding() => {
    'handle': sharedSpendFixtureHandle,
    'requestId': _review['request_id'],
    'requestDigest': _review['request_digest'],
    'accountCommitment': _review['account_commitment'],
    'reviewHash': _review['review_hash'],
    'effectHash': _review['effect_hash'],
    'shieldedSighash': _review['shielded_sighash'],
  };

  Future<Object?> _handleChannelCall(MethodCall call) async {
    channelCalls.add(call);
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    final id = arguments['id'] as String;
    return switch (call.method) {
      'startSigningScan' => {
        'version': 1,
        'id': id,
        'handle': sharedSpendFixtureHandle,
        'phase': 'scanning',
        'remainingMs': 120000,
      },
      'acknowledgeSigningScanHidden' => {
        'version': 1,
        'id': id,
        'phase': 'reviewing',
      },
      'finishSharedSpend' => {
        'version': 1,
        'id': id,
        'phase': 'response',
        'displayId': sharedSpendFixtureDisplayId,
        'frameCount': 2,
        'remainingMs': 120000,
      },
      'sharedSpendResponseFrame' => {
        'version': 1,
        'id': id,
        'displayId': arguments['displayId'],
        'index': arguments['index'],
        'count': 2,
        'size': 21,
        'modules': '0' * (21 * 21),
      },
      'cancelSigningScan' => {'version': 1, 'id': id, 'status': 'revoked'},
      'acknowledgeSharedSpendHidden' => {
        'version': 1,
        'id': id,
        'status': 'closed',
      },
      _ => throw StateError('Unexpected shared spend method ${call.method}'),
    };
  }
}
