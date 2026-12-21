import 'support/credential_operation_actor.dart';

import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/native/private_operation.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/shared_spend_fixture_service.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/native');
const _codec = StandardMethodCodec();
const _handle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const _display =
    '1212121212121212121212121212121212121212121212121212121212121212';
const _foreign =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';

final _review = jsonDecode(
  File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

Map<String, dynamic> _event(
  String id,
  String phase,
  Map<String, dynamic> result,
) => {
  'version': 1,
  'kind': 'sharedSpend',
  'id': id,
  'phase': phase,
  'result': result,
};

final class _Rig {
  _Rig({
    this.expectedNetwork = SpendNetwork.testnet,
    this.startReply,
    this.finishReply,
    this.failHiddenAck = false,
    this.reviewDuringAck = false,
    this.onHiddenFrame,
  }) {
    mockCredentialMethods(messenger, _channel, _handleCall);
    controller = SharedRequestController(
      PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      ),
      waitForHiddenFrame: () async {
        hiddenFrames++;
        await onHiddenFrame?.call(hiddenFrames);
      },
      camera: _AllowedCamera(),
      expectedNetwork: expectedNetwork,
    );
  }

  final SpendNetwork expectedNetwork;
  final Completer<Map<String, dynamic>>? startReply;
  final Completer<Map<String, dynamic>>? finishReply;
  final bool failHiddenAck;
  final bool reviewDuringAck;
  final Future<void> Function(int count)? onHiddenFrame;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late final SharedRequestController controller;
  String? id;
  int hiddenFrames = 0;
  final _reviewReplies = <String, Completer<Map<String, dynamic>>>{};

  Future<Object?> _handleCall(MethodCall call) async {
    calls.add(call);
    final arguments = Map<String, dynamic>.from(call.arguments as Map);
    final operationId = arguments['id'] as String;
    id ??= operationId;
    return switch (call.method) {
      'startSigningScan' =>
        startReply?.future ??
            {
              'version': 1,
              'id': operationId,
              'handle': _handle,
              'phase': 'scanning',
              'replacementCandidate': false,
              'signingRound': true,
            },
      'acknowledgeSigningScanHidden' => _acknowledgeScanHidden(operationId),
      'finishSharedSpend' =>
        finishReply?.future ??
            {
              'version': 1,
              'id': operationId,
              'phase': 'response',
              'displayId': _display,
              'frameCount': 2,
              'coarserFrameCounts': <int>[],
              'repairFrameCount': 0,
            },
      'cancelSigningScan' =>
        failHiddenAck
            ? throw PlatformException(code: 'failed')
            : {
                'version': 1,
                'id': operationId,
                'status': 'revoked',
                'retained': false,
              },
      'cancelSharedSpendReview' =>
        failHiddenAck
            ? throw PlatformException(code: 'failed')
            : {
                'version': 1,
                'id': operationId,
                'status': 'cancelled',
                'retained': false,
              },
      'terminateSigningOperation' => {
        'version': 1,
        'id': operationId,
        'status': 'closed',
      },
      'acknowledgeSharedSpendHidden' => throw PlatformException(
        code: 'unimplemented',
      ),
      _ => throw StateError('Unexpected method ${call.method}'),
    };
  }

  Future<Map<String, dynamic>> _acknowledgeScanHidden(
    String operationId,
  ) async {
    final pending = _reviewReplies.putIfAbsent(
      operationId,
      Completer<Map<String, dynamic>>.new,
    );
    if (reviewDuringAck && !pending.isCompleted) {
      pending.complete(_roundReply(operationId));
    }
    return pending.future;
  }

  Map<String, dynamic> _roundReply(String operationId) => {
    'version': 1,
    'id': operationId,
    'outcome': 'reviewed',
    'phase': 'reviewing',
    'ownerId': operationId,
    'reviewId': _handle,
    'binding': _handle,
    'review': signingRoundReviewFixture(operationId, _review),
  };

  Future<void> emit(Map<String, dynamic> event) =>
      messenger.handlePlatformMessage(
        _channel.name,
        _codec.encodeMethodCall(MethodCall('sharedSpendEvent', event)),
        (_) {},
      );

  Future<void> progress({int unique = 1, int expected = 2}) => emit(
    _event(id!, 'scanProgress', {
      'uniqueFragments': unique,
      'expectedFragments': expected,
    }),
  );

  Future<void> scanReady() async {
    await emit(_event(id!, 'scanReady', {'handle': _handle}));
    await flush();
  }

  Future<void> reviewReady() async {
    final pending = _reviewReplies.putIfAbsent(
      id!,
      Completer<Map<String, dynamic>>.new,
    );
    if (!pending.isCompleted) pending.complete(_roundReply(id!));
    await flush();
  }

  Future<void> flush() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> waitForClosed() async {
    for (var attempt = 0; attempt < 100 && controller.hasOwner; attempt++) {
      await flush();
    }
    expect(controller.hasOwner, isFalse);
  }

  Future<void> dispose() async {
    if (controller.hasOwner) await controller.close();
    controller.dispose();
    await flush();
    mockCredentialMethods(messenger, _channel, null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rigs = <_Rig>[];
  final fixtureControllers = <SharedRequestController>[];
  final fixtureServices = <RecordingSharedSpendService>[];

  tearDown(() async {
    for (final rig in rigs.reversed) {
      await rig.dispose();
    }
    rigs.clear();
    for (final controller in fixtureControllers.reversed) {
      controller.dispose();
    }
    fixtureControllers.clear();
    await Future<void>.delayed(Duration.zero);
    for (final service in fixtureServices.reversed) {
      await service.dispose();
    }
    fixtureServices.clear();
  });

  Future<void> flush() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  (RecordingSharedSpendService, SharedRequestController) fixtureController({
    Future<void> Function()? waitForHiddenFrame,
  }) {
    final service = RecordingSharedSpendService()..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: waitForHiddenFrame ?? () async {},
      camera: _AllowedCamera(),
    );
    fixtureServices.add(service);
    fixtureControllers.add(controller);
    return (service, controller);
  }

  SharedSpendScanSession adoptedSession(
    String id, {
    bool signingRound = true,
  }) => SharedSpendScanSession.fromUnifiedReply({
    'version': 1,
    'id': id,
    'handle': _handle,
    'phase': 'scanning',

    'replacementCandidate': false,
    'signingRound': signingRound,
  }, id);

  UnifiedRequestSelection selectedRequest(
    String id, {
    bool signingRound = true,
  }) {
    final source = UnifiedScanSession.fromReply({
      'version': 1,
      'id': id,
      'handle': 'a' * 64,
      'generation': 1,
      'phase': 'scanning',
    }, id);
    return UnifiedScanSelection.fromReply({
      'version': 1,
      'id': id,
      'handle': source.handle,
      'generation': source.generation,
      'selection': 'request',
      'session': {
        'version': 1,
        'id': id,
        'handle': _handle,
        'phase': 'scanning',

        'replacementCandidate': false,
        'signingRound': signingRound,
      },
      'requestState': 'scanning',
      'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
    }, source) as UnifiedRequestSelection;
  }

  SelectedScanSnapshot selectedSnapshot(
    UnifiedRequestSelection selection, {
    required int revision,
    required String phase,
    int uniqueFragments = 1,
    int expectedFragments = 9,

    String code = 'denied',
  }) => SelectedScanState.fromReply({
    'version': 1,
    'id': selection.session.id,
    'handle': selection.selectedHandle,
    'status': 'snapshot',
    'revision': revision,
    'phase': phase,
    'consumed': false,
    if (phase == 'scanning' || phase == 'scanReady') ...{
      'progress': {
        'uniqueFragments': uniqueFragments,
        'expectedFragments': expectedFragments,
      },
    } else
      'code': code,
  }, selection) as SelectedScanSnapshot;

  SharedRequestAdoption adoptSelectedRound(
    SharedRequestController controller,
    UnifiedRequestSelection selection,
  ) {
    final adoption = controller.prepareUnifiedSelection(
      selection.session,
      selection.requestState,
      selection.progress,
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    return adoption;
  }

  Future<(RecordingSharedSpendService, SharedRequestController, String)>
  startSuccessorOfSelectedRound() async {
    final (service, controller) = fixtureController();
    final selection = selectedRequest('6' * 64);
    final id = selection.session.id;
    service.roundReviewOverride = service.defaultRoundReview(id);
    final adoption = adoptSelectedRound(controller, selection);
    controller.applyUnifiedSelectedState(
      adoption,
      selectedSnapshot(
        selection,
        revision: 1,
        phase: 'scanReady',
        uniqueFragments: 9,
      ),
    );
    await flush();
    expect(controller.phase, RequestPhase.reviewing);
    await controller.acknowledgeRenderedReview(controller.review!);
    await controller.approve();
    expect(controller.phase, RequestPhase.responded);
    expect(service.approvals, hasLength(1));
    await controller.hideResponse(completedNormally: true);
    service.onStart = (startedId) async =>
        SharedSpendScanSession.fromUnifiedReply({
          'version': 1,
          'id': startedId,
          'handle': _foreign,
          'phase': 'scanning',

          'replacementCandidate': false,
          'signingRound': true,
        }, startedId);
    await controller.start();
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.scanHandle, _foreign);
    return (service, controller, id);
  }

  test('selected round successor accepts its new scan progress', () async {
    final (service, controller, id) = await startSuccessorOfSelectedRound();
    service.emitProgress(id, uniqueFragments: 1, expectedFragments: 3);
    await flush();
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.uniqueFragments, 1);
    expect(controller.expectedFragments, 3);
    expect(service.roundScanAcknowledgements, [id]);
    expect(service.cancellations, isEmpty);
    expect(service.approvals, hasLength(1));
  });

  test('selected round successor completes once for its new handle', () async {
    final (service, controller, id) = await startSuccessorOfSelectedRound();
    service.emitScanReady(id, handle: _foreign);
    await flush();
    expect(controller.phase, RequestPhase.reviewing);
    expect(service.roundScanAcknowledgements, [id, id]);
    final review = controller.review;
    service.emitScanReady(id, handle: _foreign);
    service.emitProgress(id, uniqueFragments: 3, expectedFragments: 3);
    await flush();
    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.review, same(review));
    expect(service.roundScanAcknowledgements, [id, id]);
    expect(service.cancellations, isEmpty);
    expect(service.approvals, hasLength(1));
  });

  test(
    'selected zero then inactive successor one then two keep exact new handles',
    () async {
      final (service, controller, id) = await startSuccessorOfSelectedRound();
      Map<String, dynamic> atRound(int index) {
        final value = service.defaultRoundReview(id)
          ..['request_digest'] = (index == 1 ? '56' : '57') * 32;
        return value;
      }

      service.roundReviewOverride = atRound(1);
      final acknowledgement = Completer<void>();
      service.onScanAcknowledge = (_) => acknowledgement.future;
      service.emitScanReady(id, handle: _foreign);
      await flush();
      expect(controller.phase, RequestPhase.verifying);
      controller.onLifecycle(AppLifecycleState.inactive);
      acknowledgement.complete();
      await flush();
      expect(controller.phase, RequestPhase.verifying);
      expect(controller.review, isNull);
      expect(service.approvals, hasLength(1));
      service.emitScanReady(id, handle: _foreign);
      await flush();
      expect(service.roundScanAcknowledgements, [id, id]);
      controller.onLifecycle(AppLifecycleState.resumed);
      await flush();
      expect(controller.phase, RequestPhase.reviewing);
      expect(
        (controller.review as SharedRoundReviewReady).review.requestDigest,
        '56' * 32,
      );
      await controller.acknowledgeRenderedReview(controller.review!);
      await controller.approve();
      await controller.hideResponse(completedNormally: true);
      expect(service.approvals, hasLength(2));

      final third = 'c' * 64;
      service.onScanAcknowledge = null;
      service.roundReviewOverride = atRound(2);
      service.onStart = (startedId) async =>
          SharedSpendScanSession.fromUnifiedReply({
            'version': 1,
            'id': startedId,
            'handle': third,
            'phase': 'scanning',

            'replacementCandidate': false,
            'signingRound': true,
          }, startedId);
      await controller.start();
      expect(controller.scanHandle, third);
      service.emitScanReady(id, handle: third);
      await flush();
      expect(controller.phase, RequestPhase.reviewing);
      expect(
        (controller.review as SharedRoundReviewReady).review.requestDigest,
        '57' * 32,
      );
      expect(service.roundScanAcknowledgements, [id, id, id]);
      expect(
        service.channelCalls
            .where((call) => call.method == 'acknowledgeSigningScanHidden')
            .map((call) => (call.arguments as Map)['handle']),
        [_handle, _foreign, third],
      );
      expect(service.approvals, hasLength(2));
      expect(service.cancellations, isEmpty);
    },
  );

  test('selected round successor rejects the old scan ready handle', () async {
    final (service, controller, id) = await startSuccessorOfSelectedRound();
    service.emitScanReady(id, handle: _foreign);
    await flush();
    expect(controller.phase, RequestPhase.reviewing);
    service.emitScanReady(id, handle: _handle);
    await flush();
    expect(controller.phase, RequestPhase.idle);
    expect(service.roundScanAcknowledgements, [id, id]);
    expect(service.approvals, hasLength(1));
  });

  for (final mailboxFirst in [true, false]) {
    test('selected signing round coalesces mailbox and stream ready with '
        '${mailboxFirst ? 'mailbox' : 'stream'} first', () async {
      final hidden = Completer<void>();
      final (service, controller) = fixtureController(
        waitForHiddenFrame: () => hidden.future,
      );
      final selection = selectedRequest('5' * 64, signingRound: true);
      final adoption = adoptSelectedRound(controller, selection);

      if (mailboxFirst) {
        controller.applyUnifiedSelectedState(
          adoption,
          selectedSnapshot(
            selection,
            revision: 1,
            phase: 'scanReady',
            uniqueFragments: 9,
          ),
        );
        service.emitScanReady(selection.session.id);
      } else {
        service.emitScanReady(selection.session.id);
        controller.applyUnifiedSelectedState(
          adoption,
          selectedSnapshot(
            selection,
            revision: 1,
            phase: 'scanReady',
            uniqueFragments: 9,
          ),
        );
      }
      await flush();

      expect(controller.phase, RequestPhase.verifying);

      expect(service.cancellations, isEmpty);
      expect(service.approvals, isEmpty);
      hidden.complete();
      await flush();

      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.review, isA<SharedRoundReviewReady>());
      expect(service.roundScanAcknowledgements, [selection.session.id]);
      expect(service.cancellations, isEmpty);
      expect(service.approvals, isEmpty);
    });
  }

  test('selected signing round ignores progress after ready', () async {
    final hidden = Completer<void>();
    final (service, controller) = fixtureController(
      waitForHiddenFrame: () => hidden.future,
    );
    final selection = selectedRequest('6' * 64, signingRound: true);
    final adoption = adoptSelectedRound(controller, selection);
    controller.applyUnifiedSelectedState(
      adoption,
      selectedSnapshot(
        selection,
        revision: 1,
        phase: 'scanReady',
        uniqueFragments: 9,
      ),
    );
    service.emitProgress(
      selection.session.id,
      uniqueFragments: 8,
      expectedFragments: 9,
    );
    await flush();

    expect(controller.phase, RequestPhase.verifying);
    expect(controller.uniqueFragments, 9);
    expect(service.cancellations, isEmpty);
    hidden.complete();
    await flush();
    expect(controller.phase, RequestPhase.reviewing);
    expect(service.roundScanAcknowledgements, [selection.session.id]);
    expect(service.approvals, isEmpty);
  });

  test(
    'selected signing round duplicate after review changes nothing',
    () async {
      final (service, controller) = fixtureController();
      final selection = selectedRequest('7' * 64, signingRound: true);
      final adoption = adoptSelectedRound(controller, selection);
      controller.applyUnifiedSelectedState(
        adoption,
        selectedSnapshot(
          selection,
          revision: 1,
          phase: 'scanReady',
          uniqueFragments: 9,
        ),
      );
      await flush();
      expect(controller.phase, RequestPhase.reviewing);
      final review = controller.review;

      service.emitScanReady(selection.session.id);
      service.emitProgress(selection.session.id, expectedFragments: 9);
      await flush();

      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.review, same(review));

      expect(service.roundScanAcknowledgements, [selection.session.id]);
      expect(service.cancellations, isEmpty);
      expect(service.approvals, isEmpty);
    },
  );

  for (final afterReview in [false, true]) {
    test('selected signing round rejects a foreign ready handle '
        '${afterReview ? 'after review' : 'while scanning'}', () async {
      final (service, controller) = fixtureController();
      final selection = selectedRequest('8' * 64, signingRound: true);
      final adoption = adoptSelectedRound(controller, selection);
      if (afterReview) {
        controller.applyUnifiedSelectedState(
          adoption,
          selectedSnapshot(
            selection,
            revision: 1,
            phase: 'scanReady',
            uniqueFragments: 9,
          ),
        );
        await flush();
        expect(controller.phase, RequestPhase.reviewing);
      }

      service.emitScanReady(selection.session.id, handle: _foreign);
      await flush();

      expect(controller.phase, RequestPhase.idle);
      if (afterReview) {
        expect(service.cancelledReviews, hasLength(1));
        expect(service.cancelledReviews.single.id, selection.session.id);
        expect(service.cancellations, isEmpty);
      } else {
        expect(service.cancellations, [selection.session.id]);
        expect(service.cancelledReviews, isEmpty);
      }
      expect(service.approvals, isEmpty);
    });
  }

  test(
    'selected multipart scan keeps its exact adoption through cover',
    () async {
      final (service, controller) = fixtureController();
      final selection = selectedRequest('9' * 64, signingRound: true);
      final adoption = adoptSelectedRound(controller, selection);
      controller.onLifecycle(AppLifecycleState.inactive);
      await flush();
      expect(controller.presentationPending, isTrue);
      expect(service.cancellations, isEmpty);
      controller.onLifecycle(AppLifecycleState.resumed);
      controller.applyUnifiedSelectedState(
        adoption,
        selectedSnapshot(
          selection,
          revision: 1,
          phase: 'scanReady',
          uniqueFragments: 9,
        ),
      );
      await flush();
      await controller.acknowledgeRenderedReview(controller.review!);
      expect(controller.canApprove, isTrue);
      expect(service.roundScanAcknowledgements, [selection.session.id]);
    },
  );

  test('selected signing round duplicate stays inert while inactive', () async {
    final (service, controller) = fixtureController();
    final selection = selectedRequest('9' * 64, signingRound: true);
    final adoption = adoptSelectedRound(controller, selection);
    controller.applyUnifiedSelectedState(
      adoption,
      selectedSnapshot(
        selection,
        revision: 1,
        phase: 'scanReady',
        uniqueFragments: 9,
      ),
    );
    await flush();
    await controller.acknowledgeRenderedReview(controller.review!);
    controller.onLifecycle(AppLifecycleState.inactive);
    service.emitScanReady(selection.session.id);
    service.emitProgress(selection.session.id, expectedFragments: 9);
    await flush();

    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.covered, isTrue);
    expect(service.roundScanAcknowledgements, [selection.session.id]);
    expect(service.cancellations, isEmpty);
    expect(service.approvals, isEmpty);
    controller.onLifecycle(AppLifecycleState.resumed);
    await flush();
    expect(controller.phase, RequestPhase.reviewing);
  });

  for (final code in ['cancelled', 'expired']) {
    test('selected signing round $code remains terminal', () async {
      final (service, controller) = fixtureController();
      final selection = selectedRequest('a' * 64, signingRound: true);
      adoptSelectedRound(controller, selection);
      service.emitError(selection.session.id, code);
      await flush();

      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasOwner, isFalse);
      expect(service.cancellations, [selection.session.id]);
      expect(service.roundScanAcknowledgements, isEmpty);
      expect(service.approvals, isEmpty);
    });
  }

  test(
    'unified request preparation is silent and starts no selected work',
    () async {
      final (service, controller) = fixtureController();
      var notifications = 0;
      controller.addListener(() => notifications++);
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession('1' * 64),
        UnifiedRequestState.scanning,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 9,
        }),
        confirmPresentation: () async {},
      );
      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasOwner, isTrue);
      expect(notifications, 0);
      expect(service.starts, isEmpty);
      expect(service.roundScanAcknowledgements, isEmpty);

      final prepared = controller.prepareUnifiedSelectionCommit(adoption);
      controller.commitUnifiedSelection(prepared);
      expect(controller.phase, RequestPhase.scanning);
      expect(controller.uniqueFragments, 1);
      expect(controller.expectedFragments, 9);
      expect(notifications, 1);
      expect(service.starts, isEmpty);
      expect(service.roundScanAcknowledgements, isEmpty);
    },
  );

  test('selected mailbox progress is retained before local commit', () {
    final (service, controller) = fixtureController();
    final selection = selectedRequest('4' * 64);
    final adoption = controller.prepareUnifiedSelection(
      selection.session,
      selection.requestState,
      selection.progress,
      confirmPresentation: () async {},
    );

    expect(
      controller.applyUnifiedSelectedState(
        adoption,
        selectedSnapshot(
          selection,
          revision: 1,
          phase: 'scanning',
          uniqueFragments: 2,
        ),
      ),
      isNull,
    );
    expect(controller.phase, RequestPhase.idle);

    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.uniqueFragments, 2);
    expect(controller.expectedFragments, 9);

    expect(service.starts, isEmpty);
  });

  test('selected mailbox rejects progress regression before commit', () {
    final (_, controller) = fixtureController();
    final selection = selectedRequest('7' * 64);
    final adoption = controller.prepareUnifiedSelection(
      selection.session,
      selection.requestState,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 2,
        'expectedFragments': 9,
      }),
      confirmPresentation: () async {},
    );

    expect(
      () => controller.applyUnifiedSelectedState(
        adoption,
        selectedSnapshot(selection, revision: 1, phase: 'scanning'),
      ),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_selected_scan_state',
        ),
      ),
    );
  });

  test(
    'selected mailbox ready advances the committed request in place',
    () async {
      final (service, controller) = fixtureController();
      final selection = selectedRequest('5' * 64);
      final adoption = controller.prepareUnifiedSelection(
        selection.session,
        selection.requestState,
        selection.progress,
        confirmPresentation: () async {},
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );

      expect(
        controller.applyUnifiedSelectedState(
          adoption,
          selectedSnapshot(
            selection,
            revision: 1,
            phase: 'scanReady',
            uniqueFragments: 9,
          ),
        ),
        isNull,
      );
      expect(controller.phase, RequestPhase.verifying);
      await flush();
      expect(service.roundScanAcknowledgements, ['5' * 64]);
    },
  );

  test(
    'selected mailbox preserves the first terminal during cleanup',
    () async {
      final (service, controller) = fixtureController();
      final selection = selectedRequest('6' * 64);
      final adoption = controller.prepareUnifiedSelection(
        selection.session,
        selection.requestState,
        selection.progress,
        confirmPresentation: () async {},
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );

      expect(
        controller.applyUnifiedSelectedState(
          adoption,
          selectedSnapshot(
            selection,
            revision: 1,
            phase: 'error',
            code: 'denied',
          ),
        ),
        'denied',
      );
      expect(
        () => controller.applyUnifiedSelectedState(
          adoption,
          selectedSnapshot(
            selection,
            revision: 2,
            phase: 'revoked',
            code: 'cancelled',
          ),
        ),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'invalid_selected_scan_state',
          ),
        ),
      );

      final forwardedDiagnostic = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'inactive',
        'nativeStatus': 5,
      });
      expect(
        await controller.closeUnifiedSelection(
          adoption,
          failure: NativeFailure(
            'invalid_selected_scan_state',
            diagnostic: forwardedDiagnostic,
          ),
        ),
        PrivateCloseOutcome.released,
      );
      expect(
        controllerMessageText(controller.message!),
        'This request was not approved. Scan a new request when you are ready.',
      );
      expect(controller.responseFailureCode, 'denied');
      expect(controller.supportDiagnostic, isNull);
      expect(service.starts, isEmpty);
    },
  );

  test(
    'unknown selected cleanup failure keeps only the bounded code',
    () async {
      final (_, controller) = fixtureController();
      final selection = selectedRequest('4' * 64);
      final adoption = controller.prepareUnifiedSelection(
        selection.session,
        selection.requestState,
        selection.progress,
        confirmPresentation: () async {},
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );

      expect(
        await controller.closeUnifiedSelection(
          adoption,
          failure: const NativeFailure('vendor-private-failure'),
        ),
        PrivateCloseOutcome.released,
      );
      expect(
        controllerMessageText(controller.message!),
        'The request could not be verified. Try scanning again.',
      );
      expect(controller.responseFailureCode, 'response_unavailable');
    },
  );

  test(
    'adopted review cannot approve before exact native pixels are absent',
    () async {
      final (service, controller) = fixtureController();
      final absence = Completer<void>();
      var confirmations = 0;
      final id = '8' * 64;
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession(id),
        UnifiedRequestState.scanReady,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 1,
        }),
        confirmPresentation: () {
          confirmations++;
          return absence.future;
        },
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );
      await flush();
      final frozen = controller.review!;
      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.canApprove, isFalse);
      await controller.approve();
      expect(service.approvals, isEmpty);
      final receipt = controller.acknowledgeRenderedReview(frozen);
      await flush();
      expect(confirmations, 1);
      expect(controller.canApprove, isFalse);
      absence.complete();
      await receipt;
      expect(controller.presentationPending, isFalse);
      expect(controller.canApprove, isTrue);
      controller.onLifecycle(AppLifecycleState.inactive);
      await flush();
      expect(controller.hasOwner, isTrue);
      expect(controller.review, same(frozen));
      controller.onLifecycle(AppLifecycleState.resumed);
      await flush();
      expect(controller.canApprove, isTrue);
      await controller.acknowledgeRenderedReview(frozen);
      expect(confirmations, 1);
    },
  );

  test('selected request cancellation confirms after the hidden frame and joins duplicate close', () async {
    final trace = <String>[];
    final hidden = Completer<void>();
    final (service, controller) = fixtureController(
      waitForHiddenFrame: () async {
        trace.add('hidden-start');
        await hidden.future;
        trace.add('hidden-done');
      },
    );
    service.onTerminate = (_) async => trace.add('native-closed');
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession('a' * 64),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () async => trace.add('presentation-ack'),
    );

    final first = controller.closeUnifiedSelection(adoption);
    final second = controller.closeUnifiedSelection(adoption);
    await flush();
    expect(trace, ['native-closed', 'hidden-start']);
    expect(service.terminated, ['a' * 64]);

    hidden.complete();
    expect(await first, PrivateCloseOutcome.released);
    expect(await second, PrivateCloseOutcome.released);
    expect(trace, [
      'native-closed',
      'hidden-start',
      'hidden-done',
      'presentation-ack',
    ]);
    expect(service.terminated, ['a' * 64]);

    var successorConfirmations = 0;
    final successor = controller.prepareUnifiedSelection(
      adoptedSession('b' * 64),
      UnifiedRequestState.scanning,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 2,
      }),
      confirmPresentation: () async => successorConfirmations++,
    );
    expect(
      await controller.closeUnifiedSelection(successor),
      PrivateCloseOutcome.released,
    );
    expect(successorConfirmations, 1);
  });

  test(
    'selected request cleanup does not repeat a completed presentation ACK',
    () async {
      final (service, controller) = fixtureController();
      var confirmations = 0;
      final id = 'c' * 64;
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession(id),
        UnifiedRequestState.scanReady,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 1,
        }),
        confirmPresentation: () async => confirmations++,
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );
      await flush();
      await controller.acknowledgeRenderedReview(controller.review!);
      expect(confirmations, 1);

      expect(
        await controller.closeUnifiedSelection(adoption),
        PrivateCloseOutcome.released,
      );
      expect(confirmations, 1);
    },
  );

  test(
    'selected request cleanup joins an in-flight presentation ACK',
    () async {
      final (service, controller) = fixtureController();
      final confirmation = Completer<void>();
      var confirmations = 0;
      final id = 'd' * 64;
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession(id),
        UnifiedRequestState.scanReady,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 1,
        }),
        confirmPresentation: () {
          confirmations++;
          return confirmation.future;
        },
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );
      await flush();
      final rendered = controller.acknowledgeRenderedReview(controller.review!);
      await flush();

      final cleanup = controller.closeUnifiedSelection(adoption);
      await flush();
      expect(confirmations, 1);
      expect(controller.phase, RequestPhase.closing);
      confirmation.complete();
      await rendered;
      expect(await cleanup, PrivateCloseOutcome.released);
      expect(confirmations, 1);
    },
  );

  test('late selected failure and inactive cannot repaint pending cleanup or successor', () async {
    final hidden = Completer<void>();
    final (service, controller) = fixtureController(
      waitForHiddenFrame: () => hidden.future,
    );
    final original = controller.prepareUnifiedSelection(
      adoptedSession('7' * 64),
      UnifiedRequestState.scanning,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 2,
      }),
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(original),
    );

    final explicitClose = controller.close(terminal: true);
    await flush();
    expect(controller.phase, RequestPhase.closing);
    expect(service.terminated, ['7' * 64]);
    expect(controller.message, isNull);

    final lateFailure = controller.closeUnifiedSelection(
      original,
      failure: const NativeFailure('invalid_selected_scan_state'),
    );
    controller.onLifecycle(AppLifecycleState.inactive);
    expect(controller.message, isNull);
    expect(controller.responseFailureCode, isNull);
    expect(controller.supportDiagnostic, isNull);
    expect(service.terminated, ['7' * 64]);

    hidden.complete();
    await explicitClose;
    expect(await lateFailure, PrivateCloseOutcome.released);
    controller.onLifecycle(AppLifecycleState.resumed);
    final successor = controller.prepareUnifiedSelection(
      adoptedSession('8' * 64),
      UnifiedRequestState.scanning,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 2,
      }),
      confirmPresentation: () async {},
    );
    expect(
      await controller.closeUnifiedSelection(
        original,
        failure: const NativeFailure('invalid_selected_scan_consume'),
      ),
      PrivateCloseOutcome.released,
    );
    expect(controller.hasOwner, isTrue);
    expect(controller.message, isNull);
    expect(controller.responseFailureCode, isNull);
    expect(controller.supportDiagnostic, isNull);
    expect(service.terminated, ['7' * 64]);

    expect(
      await controller.closeUnifiedSelection(successor),
      PrivateCloseOutcome.released,
    );
  });

  test(
    'cleanup owns the ACK when a rendered attempt returns before starting it',
    () async {
      final hiddenFrames = <Completer<void>>[];
      var blockFrames = false;
      var completeFramesImmediately = false;
      final (service, controller) = fixtureController(
        waitForHiddenFrame: () {
          if (!blockFrames || completeFramesImmediately) {
            return Future<void>.value();
          }
          final frame = Completer<void>();
          hiddenFrames.add(frame);
          return frame.future;
        },
      );
      var confirmations = 0;
      final id = 'e' * 64;
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession(id),
        UnifiedRequestState.scanReady,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 1,
        }),
        confirmPresentation: () async => confirmations++,
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );
      await flush();

      blockFrames = true;
      final rendered = controller.acknowledgeRenderedReview(controller.review!);
      await flush();
      expect(hiddenFrames, hasLength(1));
      final cleanup = controller.closeUnifiedSelection(adoption);
      await flush();
      expect(hiddenFrames, hasLength(2));

      hiddenFrames.first.complete();
      await rendered;
      expect(confirmations, 0);
      hiddenFrames.last.complete();
      expect(await cleanup, PrivateCloseOutcome.released);
      expect(confirmations, 1);

      final successor = controller.prepareUnifiedSelection(
        adoptedSession('f' * 64),
        UnifiedRequestState.scanning,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 2,
        }),
        confirmPresentation: () async {},
      );
      completeFramesImmediately = true;
      expect(
        await controller.closeUnifiedSelection(successor),
        PrivateCloseOutcome.released,
      );
    },
  );

  test('selected request presentation ACK failure stays blocked', () async {
    final (service, controller) = fixtureController();
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession('1' * 64),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () async {
        throw const NativeFailure('invalid_scan_presentation_receipt');
      },
    );

    expect(
      await controller.closeUnifiedSelection(
        adoption,
        failure: const NativeFailure('invalid_selected_scan_state'),
      ),
      PrivateCloseOutcome.failed,
    );
    expect(controller.hasCleanupFault, isTrue);
    expect(controller.phase, RequestPhase.blocked);
    expect(controller.message, SharedRequestController.cleanupMessage);
    expect(controller.responseFailureCode, 'invalid_selected_scan_state');
    expect(
      () => controller.prepareUnifiedSelection(
        adoptedSession('2' * 64),
        UnifiedRequestState.scanning,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 2,
        }),
        confirmPresentation: () async {},
      ),
      throwsA(isA<NativeFailure>()),
    );
    expect(service.terminated, ['1' * 64]);
  });
  test('adopted refusal retains a bounded code and diagnostic', () async {
    final (service, controller) = fixtureController();
    final diagnostic = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-admission',
      'reason': 'inactive',
      'nativeStatus': 5,
    });
    service.onScanAcknowledge = (_) async =>
        throw NativeFailure('vendor-private-failure', diagnostic: diagnostic);
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession('9' * 64),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await flush();

    expect(controller.phase, RequestPhase.idle);
    expect(
      controllerMessageText(controller.message!),
      contains('could not be verified'),
    );
    expect(controller.responseFailureCode, 'response_unavailable');
    expect(controller.supportDiagnostic, same(diagnostic));
  });

  test('adopted refusal retains an admitted code', () async {
    final (service, controller) = fixtureController();
    service.onScanAcknowledge = (_) async =>
        throw const NativeFailure('network_mismatch');
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession('a' * 64),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await flush();

    expect(
      controller.message,
      SharedRequestController.requestNetworkMismatchMessage,
    );
    expect(controller.responseFailureCode, 'network_mismatch');
  });

  test(
    'unified request refusals offer an update only for an unsupported version',
    () async {
      for (final refusal in [
        (
          code: 'unsupported_request',
          message: ControllerMessageCode.unsupportedRequest,
        ),
        (
          code: 'unsupported_version',
          message: ControllerMessageCode.unsupportedRequestVersion,
        ),
      ]) {
        final (service, controller) = fixtureController();
        service.onScanAcknowledge = (_) async =>
            throw NativeFailure(refusal.code);
        final adoption = controller.prepareUnifiedSelection(
          adoptedSession('a' * 64),
          UnifiedRequestState.scanReady,
          UnifiedScanProgress.fromNative({
            'uniqueFragments': 1,
            'expectedFragments': 1,
          }),
          confirmPresentation: () async {},
        );
        controller.commitUnifiedSelection(
          controller.prepareUnifiedSelectionCommit(adoption),
        );
        await flush();

        expect(controller.phase, RequestPhase.idle);
        expect(controller.message?.code, refusal.message);
        expect(
          controllerMessageText(controller.message!),
          refusal.code == 'unsupported_version'
              ? contains('Update Vizor Vault')
              : isNot(contains('Update')),
        );
        expect(controller.responseFailureCode, refusal.code);
      }
    },
  );

  test('explicit adopted close stays failure-detail free', () async {
    final (_, controller) = fixtureController();
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession('b' * 64),
      UnifiedRequestState.scanning,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 2,
      }),
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await controller.close(terminal: true);

    expect(controller.message, isNull);
    expect(controller.responseFailureCode, isNull);
    expect(controller.supportDiagnostic, isNull);
  });

  test('late adopted refusal cannot repaint its successor', () async {
    final (service, controller) = fixtureController();
    final refusal = Completer<void>();
    service.onScanAcknowledge = (_) => refusal.future;
    final first = controller.prepareUnifiedSelection(
      adoptedSession('c' * 64),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(first),
    );
    await flush();
    await controller.close(terminal: true);
    final successor = controller.prepareUnifiedSelection(
      adoptedSession('d' * 64),
      UnifiedRequestState.scanning,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 2,
      }),
      confirmPresentation: () async {},
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(successor),
    );
    refusal.completeError(const NativeFailure('network_mismatch'));
    await flush();

    expect(controller.operationId, 'd' * 64);
    expect(controller.phase, RequestPhase.scanning);
    expect(controller.message, isNull);
    expect(controller.responseFailureCode, isNull);
  });

  test('cleanup fault stays primary over an adopted refusal', () async {
    final (service, controller) = fixtureController();
    service.onScanAcknowledge = (_) async =>
        throw const NativeFailure('network_mismatch');
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession('e' * 64),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 1,
      }),
      confirmPresentation: () async => throw StateError('cleanup failed'),
    );
    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await flush();

    expect(controller.phase, RequestPhase.blocked);
    expect(controller.message, SharedRequestController.cleanupMessage);
    expect(controller.hasCleanupFault, isTrue);
    expect(controller.responseFailureCode, 'network_mismatch');
  });

  for (final duringNative in [false, true]) {
    test(
      'inactive while ${duringNative ? "native absence" : "content frame"} is pending cannot strand an untimed review',
      () async {
        var blockFrame = false;
        final frame = Completer<void>(), absence = Completer<void>();
        final (service, controller) = fixtureController(
          waitForHiddenFrame: () =>
              blockFrame ? frame.future : Future<void>.value(),
        );
        final id = '8' * 64;
        final adoption = controller.prepareUnifiedSelection(
          adoptedSession(id),
          UnifiedRequestState.scanReady,
          UnifiedScanProgress.fromNative({
            'uniqueFragments': 1,
            'expectedFragments': 1,
          }),
          confirmPresentation: () => absence.future,
        );
        controller.commitUnifiedSelection(
          controller.prepareUnifiedSelectionCommit(adoption),
        );
        await flush();
        final frozen = controller.review!;
        expect(controller.canApprove, isFalse);
        blockFrame = true;
        final ready = controller.acknowledgeRenderedReview(frozen);
        await flush();
        if (duringNative) {
          frame.complete();
          await flush();
        }
        controller.onLifecycle(AppLifecycleState.inactive);
        if (!duringNative) frame.complete();
        absence.complete();
        await ready;
        await flush();
        controller.onLifecycle(AppLifecycleState.resumed);
        await controller.acknowledgeRenderedReview(frozen);
        await flush();
        expect(controller.hasOwner, isTrue);
        expect(controller.review, same(frozen));
        expect(controller.canApprove, isTrue);
        expect(service.cancellations, isEmpty);
        expect(service.approvals, isEmpty);
      },
    );
  }

  test(
    'late presentation receipt after close cannot enable approval',
    () async {
      final (service, controller) = fixtureController();
      final absence = Completer<void>();
      final id = '9' * 64;
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession(id),
        UnifiedRequestState.scanReady,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 1,
        }),
        confirmPresentation: () => absence.future,
      );
      controller.commitUnifiedSelection(
        controller.prepareUnifiedSelectionCommit(adoption),
      );
      await flush();
      final receipt = controller.acknowledgeRenderedReview(controller.review!);
      await flush();
      final cleanup = controller.close(terminal: true);
      absence.complete();
      await receipt;
      await cleanup;
      expect(controller.canApprove, isFalse);
      expect(controller.hasOwner, isFalse);
      expect(service.approvals, isEmpty);
    },
  );

  test(
    'scan-ready adoption waits for selected hidden barrier after commit',
    () async {
      final hidden = Completer<void>();
      final (service, controller) = fixtureController(
        waitForHiddenFrame: () => hidden.future,
      );
      final adoption = controller.prepareUnifiedSelection(
        adoptedSession('2' * 64),
        UnifiedRequestState.scanReady,
        UnifiedScanProgress.fromNative({
          'uniqueFragments': 1,
          'expectedFragments': 1,
        }),
        confirmPresentation: () async {},
      );
      expect(service.roundScanAcknowledgements, isEmpty);
      final prepared = controller.prepareUnifiedSelectionCommit(adoption);
      controller.commitUnifiedSelection(prepared);
      await flush();
      expect(controller.phase, RequestPhase.verifying);
      expect(service.roundScanAcknowledgements, isEmpty);
      hidden.complete();
      await flush();
      expect(service.roundScanAcknowledgements, ['2' * 64]);
    },
  );

  _Rig rig({
    SpendNetwork expectedNetwork = SpendNetwork.testnet,
    Completer<Map<String, dynamic>>? startReply,
    Completer<Map<String, dynamic>>? finishReply,
    bool failHiddenAck = false,
    bool reviewDuringAck = false,
    Future<void> Function(int count)? onHiddenFrame,
  }) {
    final value = _Rig(
      expectedNetwork: expectedNetwork,
      startReply: startReply,
      finishReply: finishReply,
      failHiddenAck: failHiddenAck,
      reviewDuringAck: reviewDuringAck,
      onHiddenFrame: onHiddenFrame,
    );
    rigs.add(value);
    return value;
  }

  test('typed request refusals preserve cause before any approval', () async {
    for (final (code, expected) in [
      ('invalid_input', SharedRequestController.invalidInputMessage),
      ('binding_mismatch', SharedRequestController.bindingMismatchMessage),
      ('mixed_purpose', SharedRequestController.mixedPurposeMessage),
      ('signing_failed', SharedRequestController.signingFailedMessage),
      (
        'network_mismatch',
        SharedRequestController.requestNetworkMismatchMessage,
      ),
      ('resource_limit', SharedRequestController.resourceLimitMessage),
      (
        'unsupported_address',
        SharedRequestController.unsupportedAddressMessage,
      ),
      (
        'consensus_branch_expiry',
        SharedRequestController.consensusBranchExpiryMessage,
      ),
      ('expiry_out_of_range', SharedRequestController.expiryOutOfRangeMessage),
      (
        'one_time_address_verification_disabled',
        SharedRequestController.oneTimeAddressVerificationDisabledMessage,
      ),
      (
        'unsupported_request',
        const ControllerMessage(ControllerMessageCode.unsupportedRequest),
      ),
      (
        'unsupported_version',
        const ControllerMessage(
          ControllerMessageCode.unsupportedRequestVersion,
        ),
      ),
      (
        'retired_request',
        const ControllerMessage(ControllerMessageCode.retiredRequest),
      ),
    ]) {
      final value = rig();
      await value.controller.start();
      await value.emit(_event(value.id!, 'error', {'code': code}));
      await value.waitForClosed();
      expect(value.controller.message, expected);
      expect(value.controller.responseFailureCode, code);
      expect(
        controllerMessageText(expected),
        code == 'unsupported_version'
            ? contains('Update Vizor Vault')
            : code == 'retired_request'
            ? contains('Update Vizor Wallet')
            : isNot(contains('Update')),
      );
      expect(value.controller.review, isNull);
      expect(value.controller.response, isNull);
      expect(
        value.calls.where((call) => call.method == 'finishSharedSpend'),
        isEmpty,
      );
    }
  });

  test(
    'scanReady alone stops scanning and binds the typed native review',
    () async {
      final value = rig();

      await value.controller.start();
      expect(value.controller.phase, RequestPhase.scanning);
      expect(value.controller.scanHandle, _handle);

      await value.progress(unique: 3, expected: 2);
      expect(value.controller.uniqueFragments, 3);
      expect(value.controller.phase, RequestPhase.scanning);

      await value.scanReady();
      expect(value.controller.phase, RequestPhase.verifying);
      expect(value.controller.scanHandle, isNull);
      expect(value.hiddenFrames, 1);
      expect(
        value.calls.map((call) => call.method),
        contains('acknowledgeSigningScanHidden'),
      );

      await value.reviewReady();
      expect(value.controller.phase, RequestPhase.reviewing);
      expect(value.controller.canApprove, isTrue);
      expect(value.controller.review?.binding.handle, _handle);
      expect(value.controller.review?.network, SpendNetwork.testnet);
    },
  );

  test('unified signing-round session adopts and reaches its review', () async {
    final (service, controller) = fixtureController();
    final id = 'c' * 64;
    final adoption = controller.prepareUnifiedSelection(
      adoptedSession(id, signingRound: true),
      UnifiedRequestState.scanReady,
      UnifiedScanProgress.fromNative({
        'uniqueFragments': 1,
        'expectedFragments': 180,
      }),
      confirmPresentation: () async {},
    );

    controller.commitUnifiedSelection(
      controller.prepareUnifiedSelectionCommit(adoption),
    );
    await flush();

    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.review, isA<SharedRoundReviewReady>());
    expect(controller.review?.binding, isA<SharedRoundBinding>());
    expect(service.roundScanAcknowledgements, [id]);
  });

  test(
    'native phase events preserve the exact operation through approval',
    () async {
      final value = rig();

      await value.controller.start();

      await value.progress();

      await value.scanReady();

      await value.reviewReady();

      final approving = value.controller.approve();
      expect(value.controller.phase, RequestPhase.authorizing);

      await approving;
      expect(value.controller.phase, RequestPhase.responded);

      expect(value.controller.response?.displayId, _display);
      expect(value.controller.response?.frameCount, 2);
      final source = value.controller.responseSource;
      expect(source?.frameCount, 2);
      await value.controller.close();
      expect(source?.isClosed, isTrue);
      expect(value.controller.responseSource, isNull);
    },
  );

  test(
    'review emitted inside hidden ACK is admitted before its reply',
    () async {
      final value = rig(reviewDuringAck: true);

      await value.controller.start();
      await value.scanReady();

      expect(value.controller.phase, RequestPhase.reviewing);
      expect(value.controller.canApprove, isTrue);
      expect(value.controller.review?.binding.handle, _handle);
    },
  );

  test(
    'foreign events are ignored and current out-of-order events fail closed',
    () async {
      final value = rig();
      await value.controller.start();

      await value.emit(
        _event(_foreign, 'scanProgress', {
          'uniqueFragments': 1,
          'expectedFragments': 2,
        }),
      );
      expect(value.controller.phase, RequestPhase.scanning);

      await value.emit(_event(value.id!, 'review', <String, dynamic>{}));
      await value.waitForClosed();
      expect(value.controller.phase, RequestPhase.idle);
      expect(
        controllerMessageText(value.controller.message!),
        contains('could not be verified'),
      );
    },
  );

  test(
    'an exact native revocation closes without reviving its owner',
    () async {
      final value = rig();
      await value.controller.start();

      await value.emit(_event(value.id!, 'revoked', <String, dynamic>{}));
      await value.waitForClosed();

      expect(value.controller.phase, RequestPhase.idle);
      expect(value.controller.hasOwner, isFalse);
      expect(
        controllerMessageText(value.controller.message!),
        contains('Request closed'),
      );
    },
  );

  test('capture while covered still discards the signed response', () async {
    final value = rig();
    await value.controller.start();
    await value.scanReady();
    await value.reviewReady();
    await value.controller.approve();
    final source = value.controller.responseSource!;
    value.controller.onLifecycle(AppLifecycleState.inactive);
    value.controller.onLifecycle(AppLifecycleState.paused);
    await value.emit(_event(value.id!, 'revoked', {'cause': 'capture'}));
    await value.waitForClosed();
    value.controller.onLifecycle(AppLifecycleState.resumed);
    expect(source.isClosed, isTrue);
    expect(value.controller.hasOwner, isFalse);
    expect(value.controller.response, isNull);
  });

  test('a late signing cancellation preserves the capture cause', () async {
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(finishReply: finish);
    await value.controller.start();
    await value.scanReady();
    await value.reviewReady();
    final approval = value.controller.approve();
    await value.flush();
    await value.emit(_event(_foreign, 'revoked', {'cause': 'capture'}));
    expect(value.controller.phase, RequestPhase.authorizing);

    await value.emit(_event(value.id!, 'revoked', {'cause': 'capture'}));
    await value.waitForClosed();
    finish.completeError(PlatformException(code: 'vault_cancelled'));
    await approval;
    await value.flush();
    expect(value.controller.message, SharedRequestController.captureMessage);
    expect(value.controller.hasOwner, isFalse);
    expect(value.controller.response, isNull);
  });

  test('wrong-network and malformed current events fail closed', () async {
    expect(
      controllerMessageText(SharedRequestController.wrongNetworkMessage),
      'The signing network could not be verified.',
    );
    final wrongNetwork = rig(expectedNetwork: SpendNetwork.mainnet);
    await wrongNetwork.controller.start();
    await wrongNetwork.scanReady();
    await wrongNetwork.reviewReady();
    await wrongNetwork.waitForClosed();
    expect(
      wrongNetwork.controller.message,
      SharedRequestController.requestNetworkMismatchMessage,
    );

    await wrongNetwork.dispose();
    rigs.remove(wrongNetwork);

    final malformed = rig();
    await malformed.controller.start();
    await malformed.emit({
      ..._event(malformed.id!, 'scanProgress', {
        'uniqueFragments': 1,
        'expectedFragments': 2,
      }),
      'extra': false,
    });
    await malformed.waitForClosed();
    expect(
      controllerMessageText(malformed.controller.message!),
      contains('could not be verified'),
    );
  });

  test(
    'resource limit retires the scan and permits a deliberate new request',
    () async {
      final value = rig();
      await value.controller.start();
      final previous = value.controller.operationId;
      await value.emit(_event(value.id!, 'error', {'code': 'resource_limit'}));
      await value.waitForClosed();
      expect(
        value.controller.message,
        SharedRequestController.resourceLimitMessage,
      );
      expect(value.controller.phase, RequestPhase.idle);
      expect(value.controller.review, isNull);
      expect(value.controller.response, isNull);
      expect(
        value.calls.where((call) => call.method == 'finishSharedSpend'),
        isEmpty,
      );
      expect(
        value.calls.where((call) => call.method == 'cancelSigningScan'),
        hasLength(1),
      );
      expect(
        value.calls.where(
          (call) => call.method == 'acknowledgeSharedSpendHidden',
        ),
        isEmpty,
      );
      await value.controller.start();
      expect(value.controller.operationId, isNot(previous));
      expect(value.controller.phase, RequestPhase.scanning);
      expect(value.controller.message, isNull);
    },
  );

  test(
    'unsupported request kinds and versions have distinct guidance',
    () async {
      for (final refusal in [
        (
          code: 'unsupported_request',
          message: ControllerMessageCode.unsupportedRequest,
          detail: 'can’t read this signing request',
        ),
        (
          code: 'unsupported_version',
          message: ControllerMessageCode.unsupportedRequestVersion,
          detail: 'format Vizor Vault doesn’t support',
        ),
      ]) {
        final value = rig();
        await value.controller.start();
        await value.emit(_event(value.id!, 'error', {'code': refusal.code}));
        await value.waitForClosed();

        expect(value.controller.phase, RequestPhase.idle);
        expect(value.controller.review, isNull);
        expect(value.controller.response, isNull);
        expect(value.controller.message?.code, refusal.message);
        expect(
          controllerMessageText(value.controller.message!),
          contains(refusal.detail),
        );
        expect(
          controllerMessageText(value.controller.message!),
          refusal.code == 'unsupported_version'
              ? contains('Update Vizor Vault')
              : isNot(contains('Update')),
        );
        expect(
          value.calls.where((call) => call.method == 'finishSharedSpend'),
          isEmpty,
        );

        await value.dispose();
        rigs.remove(value);
      }
    },
  );

  for (final code in ['camera_timeout', 'camera_stale']) {
    test('selected camera preserves $code through cleanup', () async {
      final value = rig();
      await value.controller.start();
      value.controller.acceptSelectedCameraResult(
        value.controller.operationId!,
        value.controller.scanHandle!,
        {'ok': false, 'error': code},
      );
      await value.waitForClosed();
      expect(value.controller.responseFailureCode, code);
    });
  }

  test('current camera failure closes while inactive and stale or closed results stay ignored', () async {
    final value = rig();
    await value.controller.start();
    final id = value.controller.operationId!;
    final handle = value.controller.scanHandle!;
    value.controller.onLifecycle(AppLifecycleState.inactive);
    expect(value.controller.covered, isTrue);

    value.controller.acceptSelectedCameraResult(_foreign, handle, {
      'ok': false,
      'error': 'camera_native',
    });
    value.controller.acceptSelectedCameraResult(id, _foreign, {
      'ok': false,
      'error': 'camera_native',
    });
    await value.flush();
    expect(value.controller.phase, RequestPhase.scanning);
    expect(value.controller.responseFailureCode, isNull);
    expect(
      value.calls.where((call) => call.method == 'cancelSigningScan'),
      isEmpty,
    );

    value.controller.acceptSelectedCameraResult(id, handle, {
      'ok': false,
      'error': 'camera_native',
    });
    await value.waitForClosed();
    expect(value.controller.responseFailureCode, 'camera_native');
    expect(
      value.controller.message,
      SharedRequestController.cameraUnavailableMessage,
    );
    expect(
      value.calls.where((call) => call.method == 'cancelSigningScan'),
      hasLength(1),
    );

    value.controller.acceptSelectedCameraResult(id, handle, {
      'ok': false,
      'error': 'camera_unavailable',
    });
    await value.flush();
    expect(value.controller.responseFailureCode, 'camera_native');
    expect(
      value.calls.where((call) => call.method == 'cancelSigningScan'),
      hasLength(1),
    );

    final backgrounded = rig();
    await backgrounded.controller.start();
    final backgroundedId = backgrounded.controller.operationId!;
    final backgroundedHandle = backgrounded.controller.scanHandle!;
    backgrounded.controller.onLifecycle(AppLifecycleState.paused);
    await backgrounded.waitForClosed();
    backgrounded.controller.acceptSelectedCameraResult(
      backgroundedId,
      backgroundedHandle,
      {'ok': false, 'error': 'camera_native'},
    );
    await backgrounded.flush();
    expect(backgrounded.controller.responseFailureCode, isNull);
    expect(
      backgrounded.calls.where((call) => call.method == 'cancelSigningScan'),
      isEmpty,
    );
  });

  for (final end in ['ready', 'inactive', 'cancel', 'failure']) {
    test(
      'signing presentation follows checked response or $end failure adoption',
      () async {
        final finish = Completer<Map<String, dynamic>>();
        final value = rig(finishReply: finish);
        await value.controller.start();
        await value.scanReady();
        await value.reviewReady();
        final approval = value.controller.approve();
        var shown = false;
        unawaited(
          value.controller.resultPresentation!.then((_) => shown = true),
        );
        await value.flush();
        expect(shown, isFalse);
        expect(value.controller.phase, RequestPhase.authorizing);
        if (end == 'inactive') {
          value.controller.onLifecycle(AppLifecycleState.inactive);
        }
        if (end == 'cancel' || end == 'failure') {
          finish.complete(
            _event(value.id!, 'error', {
              'code': end == 'cancel' ? 'cancelled' : 'resource_limit',
            }),
          );
        } else {
          finish.complete({
            'version': 1,
            'id': value.id!,
            'phase': 'response',
            'displayId': _display,
            'frameCount': 2,
            'coarserFrameCounts': <int>[],
            'repairFrameCount': 0,
          });
        }
        if (end == 'inactive') {
          await value.flush();
          expect(shown, isFalse);
          expect(value.controller.response, isNull);
          value.controller.onLifecycle(AppLifecycleState.resumed);
        }
        await approval;
        await value.flush();
        expect(shown, isTrue);
        expect(value.controller.resultPresentation, isNull);
        expect(
          value.controller.phase,
          end == 'cancel'
              ? RequestPhase.reviewing
              : end == 'failure'
              ? RequestPhase.idle
              : RequestPhase.responded,
        );
        expect(
          value.calls.where((call) => call.method == 'finishSharedSpend'),
          hasLength(1),
        );
      },
    );
  }

  test(
    'a resource error during authorization keeps the signing warning',
    () async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await value.controller.start();
      await value.scanReady();
      await value.reviewReady();
      final approval = value.controller.approve();
      await value.flush();
      expect(value.controller.phase, RequestPhase.authorizing);
      await value.emit(_event(value.id!, 'error', {'code': 'resource_limit'}));
      await value.waitForClosed();
      await approval;
      expect(
        controllerMessageText(value.controller.message!),
        contains('Return to Vizor Wallet to prepare a new request'),
      );
      expect(
        value.controller.message,
        isNot(SharedRequestController.resourceLimitMessage),
      );
    },
  );

  test('a network verification error during authorization keeps the generic refusal', () async {
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(finishReply: finish);
    await value.controller.start();
    await value.scanReady();
    await value.reviewReady();
    final approval = value.controller.approve();
    await value.flush();
    expect(value.controller.phase, RequestPhase.authorizing);
    await value.emit(_event(value.id!, 'error', {'code': 'network_mismatch'}));
    await value.waitForClosed();
    await approval;
    expect(
      value.controller.message,
      SharedRequestController.wrongNetworkMessage,
    );
    expect(value.controller.responseFailureCode, 'network_mismatch');
    expect(value.controller.hasOwner, isFalse);
  });

  test('pool policy refusals close before review without signing', () async {
    for (final (code, expected) in [
      (
        "external_sapling_recipient",
        "Sapling funds can go to an Ironwood or transparent address, or stay in this vault.",
      ),
      (
        "orchard_inflow",
        "Since the network upgrade, funds can't move into Orchard. Start a new request on Vizor Wallet.",
      ),
      (
        "sapling_new_funds",
        "This request would put funds into the older Sapling pool. Start a new request on Vizor Wallet.",
      ),
    ]) {
      final value = rig();
      await value.controller.start();
      await value.emit(_event(value.id!, 'error', {'code': code}));
      await value.waitForClosed();
      expect(controllerMessageText(value.controller.message!), expected);
      expect(value.controller.review, isNull);
      expect(
        value.calls.where((call) => call.method == 'finishSharedSpend'),
        isEmpty,
      );
    }
  });

  test(
    'unsupported address closes before review with actionable copy',
    () async {
      final value = rig();
      await value.controller.start();
      await value.emit(
        _event(value.id!, 'error', {'code': 'unsupported_address'}),
      );
      await value.waitForClosed();
      expect(
        controllerMessageText(value.controller.message!),
        "This request would put funds into the older Sapling pool. Start a new request on Vizor Wallet.",
      );
      expect(value.controller.review, isNull);
      expect(
        value.calls.where((call) => call.method == 'finishSharedSpend'),
        isEmpty,
      );
    },
  );

  test('consensus branch expiry closes before review with actionable copy', () async {
    final value = rig();
    await value.controller.start();
    await value.emit(
      _event(value.id!, 'error', {'code': 'consensus_branch_expiry'}),
    );
    await value.waitForClosed();
    expect(
      value.controller.message,
      SharedRequestController.consensusBranchExpiryMessage,
    );
    expect(
      controllerMessageText(value.controller.message!),
      'This request expires before the required Zcash network upgrade starts. '
      'Return to Vizor Wallet to prepare a new request.',
    );
    expect(value.controller.review, isNull);
    expect(
      value.calls.where((call) => call.method == 'finishSharedSpend'),
      isEmpty,
    );
  });

  test(
    'close reclaims a finish reply that wins during the hidden frame',
    () async {
      final finish = Completer<Map<String, dynamic>>();
      final concealment = Completer<void>();
      final value = rig(
        finishReply: finish,
        onHiddenFrame: (count) =>
            count == 2 ? concealment.future : Future<void>.value(),
      );
      await value.controller.start();
      await value.scanReady();
      await value.reviewReady();

      final approval = value.controller.approve();
      await value.flush();
      await value.flush();
      expect(value.controller.phase, RequestPhase.authorizing);
      final closing = value.controller.close();
      await value.flush();
      expect(value.controller.phase, RequestPhase.closing);
      expect(
        value.calls.map((call) => call.method),
        contains('cancelSharedSpendReview'),
      );

      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        'frameCount': 1,
        'coarserFrameCounts': <int>[],
        'repairFrameCount': 0,
      });
      await value.flush();
      concealment.complete();
      await Future.wait([approval, closing]);

      expect(value.controller.phase, RequestPhase.idle);
      expect(value.controller.response, isNull);
      expect(value.controller.hasUnconfirmedResponse, isTrue);
      expect(
        value.controller.message,
        SharedRequestController.unconfirmedResponseMessage,
      );
      final hiddenAck = value.calls.lastWhere(
        (call) => call.method == 'cancelSharedSpendReview',
      );
      expect(hiddenAck.arguments, {
        'version': 1,
        'id': value.id,
        'reviewId': _handle,
      });
    },
  );

  test(
    'native revoke drains without a finish reply suppressed by cancellation',
    () async {
      final finish = Completer<Map<String, dynamic>>();
      final value = rig(finishReply: finish);
      await value.controller.start();
      await value.scanReady();
      await value.reviewReady();

      final approval = value.controller.approve();
      await value.flush();
      await value.flush();
      await value.emit(_event(value.id!, 'revoked', <String, dynamic>{}));
      await approval;
      await value.waitForClosed();

      expect(value.controller.phase, RequestPhase.idle);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.hasUnconfirmedResponse, isFalse);
      final hiddenAck = value.calls.lastWhere(
        (call) => call.method == 'cancelSharedSpendReview',
      );
      expect(hiddenAck.arguments, {
        'version': 1,
        'id': value.id,
        'reviewId': _handle,
      });

      finish.complete({
        'version': 1,
        'id': value.id,
        'phase': 'response',
        'displayId': _display,
        'frameCount': 1,
        'coarserFrameCounts': <int>[],
        'repairFrameCount': 0,
      });
      await value.flush();
      expect(value.controller.hasUnconfirmedResponse, isFalse);
      expect(value.controller.response, isNull);
    },
  );

  test(
    'background closes camera startup and late start cannot revive it',
    () async {
      final start = Completer<Map<String, dynamic>>();
      final value = rig(startReply: start);
      final opening = value.controller.start();
      await value.flush();
      expect(value.controller.phase, RequestPhase.authenticating);

      value.controller.onLifecycle(AppLifecycleState.inactive);
      expect(value.controller.hasOwner, isTrue);
      expect(value.controller.covered, isTrue);
      value.controller.onLifecycle(AppLifecycleState.paused);
      await value.flush();

      start.complete({
        'version': 1,
        'id': value.id,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
      });
      await opening;
      await value.waitForClosed();
      value.controller.onLifecycle(AppLifecycleState.resumed);

      expect(value.controller.phase, RequestPhase.idle);
      expect(value.controller.scanHandle, isNull);
      expect(value.controller.hasOwner, isFalse);
    },
  );

  test('uncertain cleanup remains blocked across retirement checks', () async {
    final value = rig(failHiddenAck: true);
    await value.controller.start();

    await value.controller.close();

    expect(value.controller.phase, RequestPhase.blocked);
    expect(value.controller.hasCleanupFault, isTrue);
    expect(value.controller.canStart, isFalse);
    expect(value.controller.canAcceptVerifiedRetirement, isFalse);
    expect(
      value.controller.acceptVerifiedVaultRetirement,
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'vault_storage',
        ),
      ),
    );
  });

  test(
    'typed start fault before cleanup ACK remains blocked after cleanup',
    () async {
      final (service, controller) = fixtureController();
      final opening = Completer<SharedSpendScanSession>();
      final acknowledgement = Completer<void>();
      service.onStart = (_) => opening.future;
      service.onNativeCleanup = (_) => acknowledgement.future;

      final starting = controller.start();
      await flush();
      final closing = controller.close();
      opening.completeError(const CustodyFault.missing());
      await flush();
      expect(controller.phase, RequestPhase.closing);

      acknowledgement.complete();
      await Future.wait([starting, closing]);

      expect(controller.phase, RequestPhase.blocked);
      expect(controller.custodyFault?.kind, CustodyFaultKind.missing);
      expect(controller.hasCleanupFault, isFalse);
      expect(controller.message, SharedRequestController.walletAccessMessage);
    },
  );

  test('typed start fault after cleanup ACK blocks until retirement invalidates it', () async {
    final (service, controller) = fixtureController();
    final opening = Completer<SharedSpendScanSession>();
    service.onStart = (_) => opening.future;

    final starting = controller.start();
    await flush();
    await controller.close();
    expect(controller.phase, RequestPhase.idle);

    opening.completeError(const CustodyFault.corrupt());
    await starting;

    expect(controller.phase, RequestPhase.blocked);
    expect(controller.custodyFault?.kind, CustodyFaultKind.corrupt);
    expect(controller.message, SharedRequestController.walletAccessMessage);
  });

  test('a replacement generation ignores the old typed start fault', () async {
    final (service, controller) = fixtureController();
    final firstOpening = Completer<SharedSpendScanSession>();
    var starts = 0;
    service.onStart = (id) {
      starts++;
      return starts == 1 ? firstOpening.future : service.session(id);
    };

    final firstStart = controller.start();
    await flush();
    await controller.close();
    await controller.start();
    expect(controller.phase, RequestPhase.scanning);

    firstOpening.completeError(const CustodyFault.missing());
    await firstStart;

    expect(controller.phase, RequestPhase.scanning);
    expect(controller.custodyFault, isNull);
    expect(controller.operationId, service.starts.last);
  });

  test(
    'typed finish fault before cleanup ACK remains blocked after revocation',
    () async {
      final (service, controller) = fixtureController();
      final finishing = Completer<SharedSpendResponse>();
      final acknowledgement = Completer<void>();
      service.onFinish = (_, _) => finishing.future;
      service.onNativeCleanup = (_) => acknowledgement.future;

      await controller.start();
      service.emitScanReady(controller.operationId!);
      await flush();
      await service.emitReview(controller.operationId!);
      final approval = controller.approve();
      await flush();
      service.emitRevoked(controller.operationId!);
      finishing.completeError(const CustodyFault.missing());
      await flush();
      expect(controller.phase, RequestPhase.closing);

      acknowledgement.complete();
      await approval;
      while (controller.hasOwner) {
        await flush();
      }

      expect(controller.phase, RequestPhase.blocked);
      expect(controller.custodyFault?.kind, CustodyFaultKind.missing);
      expect(controller.hasCleanupFault, isFalse);
    },
  );

  test(
    'typed finish fault after cleanup ACK still blocks the retired generation',
    () async {
      final (service, controller) = fixtureController();
      final finishing = Completer<SharedSpendResponse>();
      service.onFinish = (_, _) => finishing.future;

      await controller.start();
      service.emitScanReady(controller.operationId!);
      await flush();
      await service.emitReview(controller.operationId!);
      final approval = controller.approve();
      await flush();
      service.emitRevoked(controller.operationId!);
      await approval;
      while (controller.hasOwner) {
        await flush();
      }
      expect(controller.phase, RequestPhase.idle);

      finishing.completeError(const CustodyFault.corrupt());
      await flush();

      expect(controller.phase, RequestPhase.blocked);
      expect(controller.custodyFault?.kind, CustodyFaultKind.corrupt);
      expect(controller.hasCleanupFault, isFalse);
    },
  );

  test('generic late storage failure does not become custody', () async {
    final (service, controller) = fixtureController();
    final finishing = Completer<SharedSpendResponse>();
    service.onFinish = (_, _) => finishing.future;

    await controller.start();
    service.emitScanReady(controller.operationId!);
    await flush();
    await service.emitReview(controller.operationId!);
    final approval = controller.approve();
    await flush();
    service.emitRevoked(controller.operationId!);
    await approval;
    while (controller.hasOwner) {
      await flush();
    }

    finishing.completeError(const NativeFailure('storage'));
    await flush();

    expect(controller.phase, RequestPhase.blocked);
    expect(controller.custodyFault, isNull);
    expect(controller.hasCleanupFault, isTrue);
    expect(controller.message, SharedRequestController.cleanupMessage);
  });

  test('generic failures use stage-specific actionable copy', () async {
    final (openingService, openingController) = fixtureController();
    openingService.onStart = (_) async {
      throw const NativeFailure('native');
    };

    await openingController.start();
    expect(
      controllerMessageText(openingController.message!),
      'The request could not be verified. Try scanning again.',
    );

    openingController.dispose();
    fixtureControllers.remove(openingController);
    await openingService.dispose();
    fixtureServices.remove(openingService);

    final (signingService, signingController) = fixtureController();
    signingService.onFinish = (_, _) async {
      throw const NativeFailure('native');
    };
    await signingController.start();
    signingService.emitScanReady(signingController.operationId!);
    await flush();
    await signingService.emitReview(signingController.operationId!);

    await signingController.approve();

    expect(
      controllerMessageText(signingController.message!),
      "This request couldn't be signed. Return to Vizor Wallet to prepare a new request.",
    );
    expect(signingController.supportDiagnostic, isNull);
  });

  test(
    'signing failure retains bounded support details without changing copy',
    () async {
      final (service, controller) = fixtureController();
      service.onFinish = (_, _) async {
        throw NativeFailure(
          'native',
          diagnostic: NativeSupportDiagnostic.fromNative({
            'version': 1,
            'phase': 'signing-round-finish',
            'reason': 'native',
            'nativeStatus': 8,
          }),
        );
      };
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await flush();
      await service.emitReview(controller.operationId!);

      await controller.approve();

      expect(
        controllerMessageText(controller.message!),
        "This request couldn't be signed. Return to Vizor Wallet to prepare a new request.",
      );
      expect(controller.supportDiagnostic?.phase, 'signing-round-finish');
      expect(controller.supportDiagnostic?.reason, 'native');
      expect(controller.supportDiagnostic?.nativeStatus, 8);
    },
  );

  test(
    'experimental refusal during signing keeps its Settings action copy',
    () async {
      final (service, controller) = fixtureController();
      service.onFinish = (_, _) async =>
          throw const NativeFailure('one_time_address_verification_disabled');
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await flush();
      await service.emitReview(id);

      await controller.approve();

      expect(
        controller.message,
        SharedRequestController.oneTimeAddressVerificationDisabledMessage,
      );
      expect(
        controllerMessageText(controller.message!),
        'Enable one-time address verification in Settings to use this request.',
      );
      expect(controller.review, isNull);
      expect(controller.canStart, isTrue);
    },
  );

  test('approval cancellation restores the exact review', () async {
    final (service, controller) = fixtureController();
    var finishes = 0;
    service.onFinish = (id, binding) async {
      finishes++;
      if (finishes == 1) {
        throw const NativeFailure('cancelled');
      }
      return service.response(id, binding);
    };

    await controller.start();
    final id = controller.operationId!;
    service.emitScanReady(id);
    await flush();
    await service.emitReview(id);
    final review = controller.review;

    await controller.approve();

    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.review, same(review));

    expect(controller.canApprove, isTrue);
    expect(controller.hasOwner, isTrue);
    expect(
      service.channelCalls.map((call) => call.method),
      isNot(contains('acknowledgeSharedSpendHidden')),
    );

    await controller.approve();

    expect(finishes, 2);
    expect(controller.phase, RequestPhase.responded);
    expect(controller.response, isNotNull);
  });

  test('a response with a different frame count is never published', () async {
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(finishReply: finish);
    final controller = value.controller;
    await controller.start();
    await value.scanReady();
    await value.reviewReady();
    final reviewed = (controller.review! as SharedRoundReviewReady).review;
    expect(reviewed.projectedResponseFragments, 2);
    final approval = controller.approve();
    finish.complete({
      'version': 1,
      'id': value.id,
      'phase': 'response',
      'displayId': _display,
      'frameCount': 1,
      'coarserFrameCounts': <int>[],
      'repairFrameCount': 0,
    });
    await approval;
    expect(controller.phase, RequestPhase.idle);
    expect(controller.responseSource, isNull);
    expect(controller.response, isNull);
    expect(controller.hasOwner, isFalse);
  });

  test('inactive signing reply retains its exact owner until resume', () async {
    final finish = Completer<Map<String, dynamic>>();
    final value = rig(finishReply: finish);
    final controller = value.controller;
    await controller.start();
    await value.scanReady();
    await value.reviewReady();
    expect(controller.canApprove, isTrue);

    final approval = controller.approve();
    await value.flush();
    expect(controller.phase, RequestPhase.authorizing);

    controller.onLifecycle(AppLifecycleState.inactive);
    finish.complete({
      'version': 1,
      'id': value.id,
      'phase': 'response',
      'displayId': _display,
      'frameCount': (controller.review! as SharedRoundReviewReady)
          .review
          .projectedResponseFragments,
      'coarserFrameCounts': <int>[],
      'repairFrameCount': 0,
    });
    await value.flush();
    expect(controller.phase, RequestPhase.authorizing);
    expect(controller.response, isNull);

    controller.onLifecycle(AppLifecycleState.resumed);
    await approval;
    await value.flush();

    expect(controller.phase, RequestPhase.responded);
    expect(controller.hasOwner, isTrue);
    expect(controller.response?.id, value.id);
    expect(
      value.calls.map((call) => call.method),
      isNot(contains('terminateSigningOperation')),
    );
  });

  for (final (code, expected) in <(Object, ControllerMessage)>[
    ('expired', SharedRequestController.approvalTimedOutMessage),
    (
      'denied',
      const ControllerMessage(ControllerMessageCode.signingNotApproved),
    ),
    ('cleanupUncertain', SharedRequestController.cleanupMessage),
    ('inactive', SharedRequestController.signingFailedMessage),
    ('busy', SharedRequestController.signingFailedMessage),
    (
      {'code': 'binding_mismatch'},
      SharedRequestController.bindingMismatchMessage,
    ),
    (
      {
        'nativeStatus': 33,
        'diagnostic': {
          'version': 1,
          'phase': 'signing-round-finish',
          'reason': 'native',
          'nativeStatus': 33,
        },
      },
      SharedRequestController.quantumStorageNotOwnedMessage,
    ),
  ]) {
    test('credential finish $code keeps the approval outcome', () async {
      final (service, controller) = fixtureController();
      final credentials = CredentialRouteController(CredentialOperationActor());
      addTearDown(credentials.dispose);
      final client = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: credentials,
      );
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await flush();
      await service.emitReview(id);
      var calls = 0;
      service.onFinish = (id, binding) async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(_channel, (call) async {
          expect(call.method, 'finishSharedSpend');
          calls++;
          return {
            'version': 1,
            'operation': (call.arguments as Map)['operation'],
            if (code is String) ...{
              'next': 'failed',
              'code': code,
            } else ...{
              'next': 'done',
              'result': {
                'outcome': 'completed',
                'selectionSession': null,
                'biometricEnrollmentRetired': false,
                'value': {
                  'version': 1,
                  'context': fixtureWalletContext().fields,
                  'kind': 'sharedSpend',
                  'id': id,
                  'phase': 'error',
                  'result': code,
                },
              },
            },
          };
        });
        try {
          return await client.finish(id, binding);
        } finally {
          service.installChannel();
        }
      };
      await controller.approve();
      await flush();
      expect(calls, 1);
      expect(controller.message, expected);
      expect(controller.response, isNull);
      if (code is Map && code.containsKey('nativeStatus')) {
        expect(controller.supportDiagnostic?.nativeStatus, 33);
      }
      expect(controller.hasCleanupFault, code == 'cleanupUncertain');
      if (code == 'expired') {
        expect(controller.phase, RequestPhase.reviewing);
        expect(controller.canApprove, isTrue);
        expect(controller.approvalAttempt, 1);
        return;
      }
      expect(
        controller.phase,
        code == 'cleanupUncertain' ? RequestPhase.blocked : RequestPhase.idle,
      );
      expect(controller.review, isNull);
      expect(controller.hasOwner, isFalse);
    });
  }
  for (final platform in ['Android', 'iOS']) {
    test(
      '$platform inactive finish keeps the same review for a fresh gesture',
      () async {
        final credentials = CredentialRouteController(
          CredentialOperationActor(),
        );
        addTearDown(credentials.dispose);
        final client = PlatformSigningRoundClient(
          selectedContext: fixtureWalletContext,
          credentialOperations: credentials,
        );
        final (service, controller) = fixtureController();
        await controller.start();
        final id = controller.operationId!;
        service.emitScanReady(id);
        await flush();
        await service.emitReview(id);
        final frozen = controller.review!;
        service.onFinish = (id, binding) async {
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(_channel, (call) async {
            expect(call.method, 'finishSharedSpend');
            controller.onLifecycle(AppLifecycleState.inactive);
            if (platform == 'Android') {
              throw PlatformException(code: 'vault_inactive');
            }
            return {
              'version': 1,
              'context': fixtureWalletContext().fields,
              'kind': 'sharedSpend',
              'id': id,
              'phase': 'error',
              'result': {'code': 'inactive'},
            };
          });
          try {
            return await client.finish(id, binding);
          } finally {
            service.installChannel();
          }
        };
        await controller.approve();
        expect(controller.canApprove, isFalse);
        controller.onLifecycle(AppLifecycleState.resumed);
        await flush();
        expect(controller.review, same(frozen));
        expect(controller.canApprove, isTrue);
        expect(service.terminated, isEmpty);
        service.onFinish = null;
        await controller.approve();
        expect(controller.response?.id, id);
      },
    );
  }

  test(
    'approval timeout restores the frozen review until a fresh approval',
    () async {
      final (service, controller) = fixtureController();
      service.onFinish = (_, _) async {
        throw const NativeFailure('expired');
      };

      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await flush();
      await service.emitReview(id);

      final review = controller.review;
      await controller.approve();
      await flush();

      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.review, same(review));
      expect(
        controller.message,
        SharedRequestController.approvalTimedOutMessage,
      );
      expect(controller.approvalAttempt, 1);
      expect(controller.response, isNull);
      expect(service.terminated, isEmpty);
      service.onFinish = null;
      await controller.approve();
      expect(controller.response?.id, id);
      expect(controller.message, isNull);
    },
  );

  test(
    'response failure visibility fences identity and bounds support fields',
    () async {
      final (service, controller) = fixtureController();
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await flush();
      await service.emitReview(id);
      await controller.approve();
      expect(controller.phase, RequestPhase.responded);

      const stale = NativeFailure('native');
      await controller.responsePresentationUnavailable(
        operationId: _foreign,
        displayId: _display,
        boundary: ResponseFailureBoundary.presentationLease,
        failure: stale,
      );
      await controller.responsePresentationUnavailable(
        operationId: id,
        displayId: _foreign,
        boundary: ResponseFailureBoundary.responseFrame,
        failure: stale,
      );
      expect(controller.phase, RequestPhase.responded);
      expect(controller.responseFailureBoundary, isNull);
      expect(controller.responseFailureCode, isNull);

      final diagnostic = NativeSupportDiagnostic.fromNative(const {
        'version': 1,
        'phase': 'signing-response-frame-0',
        'reason': 'native',
        'nativeStatus': 8,
      });
      await controller.responsePresentationUnavailable(
        operationId: id,
        displayId: _display,
        boundary: ResponseFailureBoundary.responseFrame,
        failure: NativeFailure('private-provider-text', diagnostic: diagnostic),
      );

      expect(controller.phase, RequestPhase.idle);
      expect(controller.hasUnconfirmedResponse, isTrue);
      expect(
        controller.responseFailureBoundary,
        ResponseFailureBoundary.responseFrame,
      );
      expect(controller.responseFailureCode, 'response_unavailable');
      expect(controller.supportDiagnostic, same(diagnostic));
      expect(controller.supportDiagnostic?.nativeStatus, 8);
    },
  );

  test(
    'signing revocation keeps its stage when denial arrives later',
    () async {
      final (service, controller) = fixtureController();
      final finishing = Completer<SharedSpendResponse>();
      service.onFinish = (_, _) => finishing.future;
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await flush();
      await service.emitReview(id);
      final approval = controller.approve();
      await flush();
      expect(controller.phase, RequestPhase.authorizing);

      service.emitRevoked(id);
      while (controller.hasOwner) {
        await flush();
      }
      const expected =
          'Signing stopped. Scan a new request when you are ready.';
      expect(controllerMessageText(controller.message!), expected);
      expect(controller.phase, RequestPhase.idle);
      expect(service.cancelledReviews.map((entry) => entry.id), [id]);

      finishing.completeError(const NativeFailure('denied'));
      await approval;
      await flush();
      expect(
        controllerMessageText(controller.message!),
        'Signing was not approved. Scan a new request when you are ready.',
      );
      expect(controller.canStart, isTrue);
      expect(service.cancelledReviews.map((entry) => entry.id), [id]);
      expect(controller.response, isNull);
    },
  );

  test('cancelled failures describe the stage that was cancelled', () async {
    final (openingService, openingController) = fixtureController();
    openingService.onStart = (_) async {
      throw const NativeFailure('cancelled');
    };

    await openingController.start();
    expect(
      controllerMessageText(openingController.message!),
      'This request was stopped. Start a new scan when you are ready.',
    );

    openingController.dispose();
    fixtureControllers.remove(openingController);
    await openingService.dispose();
    fixtureServices.remove(openingService);

    final (signingService, signingController) = fixtureController();
    signingService.onFinish = (_, _) async {
      throw const NativeFailure('denied');
    };
    await signingController.start();
    signingService.emitScanReady(signingController.operationId!);
    await flush();
    await signingService.emitReview(signingController.operationId!);

    await signingController.approve();

    expect(
      controllerMessageText(signingController.message!),
      'Signing was not approved. Scan a new request when you are ready.',
    );
  });

  for (final signing in [false, true]) {
    test(
      'settled ${signing ? 'signing' : 'review'} denial survives lifecycle changes',
      () async {
        final (service, controller) = fixtureController();
        if (signing) {
          service.onFinish = (_, _) async =>
              throw const NativeFailure('denied');
        } else {
          service.onScanAcknowledge = (_) async =>
              throw const NativeFailure('denied');
        }
        await controller.start();
        final id = controller.operationId!;
        service.emitScanReady(id);
        await flush();
        if (signing) {
          await service.emitReview(id);
          await controller.approve();
        }
        expect(controller.phase, RequestPhase.idle);
        expect(controller.hasOwner, isFalse);
        final expected = signing
            ? 'Signing was not approved. Scan a new request when you are ready.'
            : 'This request was not approved. Scan a new request when you are ready.';
        expect(controllerMessageText(controller.message!), expected);
        final terminations = List.of(service.terminated);
        final reviewCancellations = List.of(service.cancelledReviews);
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.paused,
          AppLifecycleState.resumed,
        ]) {
          controller.onLifecycle(state);
          await flush();
          expect(controllerMessageText(controller.message!), expected);
          expect(controller.hasOwner, isFalse);
          if (signing) {
            expect(service.cancelledReviews.map((entry) => entry.id), [id]);
          } else {
            expect(service.cancellations, [id]);
          }
          expect(service.terminated, terminations);
          expect(service.cancelledReviews, reviewCancellations);
        }
        expect(controller.canStart, isTrue);
      },
    );
  }

  test(
    'settled response ambiguity remains sticky across lifecycle changes',
    () async {
      final (service, controller) = fixtureController();
      await controller.start();
      final id = controller.operationId!;
      service.emitScanReady(id);
      await flush();
      await service.emitReview(id);
      await controller.approve();
      await controller.close();
      expect(controller.hasOwner, isFalse);
      expect(controller.hasUnconfirmedResponse, isTrue);
      final terminations = List.of(service.terminated);
      final reviewCancellations = List.of(service.cancelledReviews);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.paused,
        AppLifecycleState.resumed,
      ]) {
        controller.onLifecycle(state);
        await flush();
        expect(
          controller.message,
          SharedRequestController.unconfirmedResponseMessage,
        );
        expect(controller.hasUnconfirmedResponse, isTrue);
        expect(service.terminated, [id]);
        expect(service.terminated, terminations);
        expect(service.cancelledReviews, reviewCancellations);
      }
    },
  );

  test('settled cleanup failure stays blocked with its message after lifecycle changes', () async {
    final value = rig(failHiddenAck: true);
    await value.controller.start();
    await value.controller.close();
    expect(value.controller.hasOwner, isFalse);
    expect(value.controller.phase, RequestPhase.blocked);
    final calls = value.calls.length;
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.paused,
      AppLifecycleState.resumed,
    ]) {
      value.controller.onLifecycle(state);
      await value.flush();
      expect(value.controller.message, SharedRequestController.cleanupMessage);
      expect(value.controller.hasCleanupFault, isTrue);
      expect(value.controller.canStart, isFalse);
      expect(value.calls, hasLength(calls));
    }
  });

  for (final phase in [
    RequestPhase.scanning,
    RequestPhase.reviewing,
    RequestPhase.responded,
  ]) {
    test('inactive ${phase.name} retains its exact private owner', () async {
      final (service, controller) = fixtureController();
      await controller.start();
      final id = controller.operationId!;
      if (phase != RequestPhase.scanning) {
        service.emitScanReady(id);
        await flush();
        await service.emitReview(id);
        if (phase == RequestPhase.responded) await controller.approve();
      }
      expect(controller.phase, phase);
      final review = controller.review;
      final response = controller.response;
      controller.onLifecycle(AppLifecycleState.inactive);
      await flush();
      expect(controller.phase, phase);
      expect(controller.hasOwner, isTrue);
      expect(controller.covered, isTrue);
      expect(controller.review, same(review));
      expect(controller.response, same(response));
      expect(service.terminated, isEmpty);
      expect(service.cancellations, isEmpty);
      expect(
        service.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );

      controller.onLifecycle(AppLifecycleState.resumed);
      await flush();
      expect(controller.hasOwner, isTrue);
      expect(controller.covered, isFalse);
      expect(controller.phase, phase);
      expect(controller.operationId, id);
      expect(service.terminated, isEmpty);
    });
  }
}
