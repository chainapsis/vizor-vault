import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/private_operation.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/independent_scan_cancel_cases.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/wallet_context_fixture.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

typedef Reply = Map<String, dynamic>;

Reply _failure(String id) => {
  'version': 1,
  'id': id,
  'kind': 'sharedSpend',
  'phase': 'error',
  'result': {'code': 'native'},
};

final mutations = <String, void Function(Reply)>{
  'missing retained': (r) => r.remove('retained'),
  'extra key': (r) => r['extra'] = null,
  'retained null': (r) => r['retained'] = null,
  'retained integer': (r) => r['retained'] = 1,
  'retained string': (r) => r['retained'] = 'true',
  'wrong id': (r) => r['id'] = '44' * 32,
  'wrong version': (r) => r['version'] = 2,
  'unknown status': (r) => r['status'] = 'cancelled',
  'missing status': (r) => r.remove('status'),
  'missing id': (r) => r.remove('id'),
  'missing version': (r) => r.remove('version'),
  'version as double': (r) => r['version'] = 1.0,
  'status as boolean': (r) => r['status'] = true,
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final table = independentScanCancelTable;
  final id = table['request_id'] as String;
  final rows = (table['cases'] as List).cast<Reply>();
  final handle = 'cd' * 32;

  // Public input only. The production client is the sole reply decoder.
  Future<dynamic> cancelWith(Object? reply, {bool withHandle = true}) async {
    final client = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
    );
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return reply;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    try {
      // Require a typed result from the real production MethodChannel decoder.
      final Future<dynamic> result = client.cancel(
        id,
        handle: withHandle ? handle : null,
      );
      return await result;
    } finally {
      expect(calls.map((call) => call.method), ['cancelSigningScan']);
      expect(calls.single.arguments, {
        'version': 1,
        'id': id,
        if (withHandle) 'handle': handle,
      });
    }
  }

  test('table includes every planned mutation and six rows', () {
    expect(rows, hasLength(6));
    expect(
      mutations.keys,
      containsAll(table['invalid_reply_mutations'] as List),
    );
    for (final row in rows) {
      expect(row['reply']['id'], id);
    }
  });

  for (final (index, row) in rows.indexed) {
    test('client row $index ${row["state"]}', () async {
      final reply = row['reply'] as Reply;
      final dynamic result = await cancelWith(reply, withHandle: index != 0);
      expect(result, isNotNull);
      expect(result, isNot(isA<Map>()));
      final Object status = result.status;
      expect(status is Enum ? status.name : status, reply['status']);
      expect(result.retained, reply['retained']);
    });
  }

  for (final entry in mutations.entries) {
    test('client malformed ${entry.key}', () async {
      final reply = Reply.from(rows[2]['reply'] as Map);
      entry.value(reply);
      await expectLater(
        cancelWith(reply),
        throwsA(
          isA<NativeFailure>().having(
            (e) => e.code,
            'cleanup rejection',
            'shared_spend_cleanup',
          ),
        ),
      );
    });
  }
  test('client preserves typed failure', () async {
    await expectLater(
      cancelWith(_failure(id)),
      throwsA(
        isA<NativeFailure>().having(
          (e) => e.code,
          'original refusal',
          'native',
        ),
      ),
    );
  });

  // The shared fixture uses PlatformSigningRoundClient for start, approval,
  // cancellation and redisplay. Only the synthetic native channel reply varies.
  Future<void> exercise({
    required bool prior,
    required Reply Function(String) reply,
    required PrivateCloseOutcome expected,
    bool terminalDuringCancel = false,
  }) async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
    );
    final pending = Completer<Object?>();
    addTearDown(() async {
      if (!pending.isCompleted) pending.complete(null);
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await controller.start();
    final owner = controller.operationId!;
    final nextHandle = 'bc' * 32;
    if (prior) {
      service.emitScanReady(owner);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.phase, RequestPhase.reviewing);
      await controller.approve();
      expect(controller.phase, RequestPhase.responded);
      await controller.hideResponse();
      expect(controller.canRedisplayResponse, isTrue);
      service.transformReply = (method, value) => method == 'startSigningScan'
          ? {...value as Map, 'handle': nextHandle}
          : value;
      await controller.start();
      expect(controller.operationId, owner);
    }
    expect(controller.phase, RequestPhase.scanning);
    final approvals = prior ? [owner] : <String>[];
    expect(service.approvals, approvals);
    service.transformReply = (method, value) =>
        method == 'cancelSigningScan' ? pending.future : value;
    var settled = false;
    final closing = controller.closePresentation().whenComplete(
      () => settled = true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      service.channelCalls
          .where((call) => call.method == 'cancelSigningScan')
          .single
          .arguments,
      {
        'version': 1,
        'id': owner,
        'handle': prior ? nextHandle : sharedSpendFixtureHandle,
      },
    );
    expect(settled, isFalse);
    expect(controller.phase, RequestPhase.closing);
    expect(controller.canStart, isFalse);
    expect(controller.canRedisplayResponse, isFalse);
    final terminal = terminalDuringCancel
        ? controller.close(terminal: true)
        : null;
    pending.complete(reply(owner));
    final outcome = await closing;
    await terminal;
    final retained = expected == PrivateCloseOutcome.retainedResponse;
    final blocked = expected == PrivateCloseOutcome.failed;
    expect(service.cancelCalls, [
      (id: owner, handle: prior ? nextHandle : sharedSpendFixtureHandle),
    ]);
    expect(service.cancelledReviews, isEmpty);
    expect(service.terminated, terminalDuringCancel ? [owner] : isEmpty);
    expect(service.approvals, approvals);
    expect(
      [
        outcome,
        controller.phase,
        controller.hasCleanupFault,
        controller.operationId,
        controller.canRedisplayResponse,
        controller.canStart,
      ],
      [
        expected,
        blocked ? RequestPhase.blocked : RequestPhase.idle,
        blocked,
        retained ? owner : null,
        retained,
        !blocked,
      ],
    );
    await controller.redisplayResponse();
    expect(service.redisplays, retained ? [owner] : isEmpty);
    expect(service.approvals, approvals);
    if (retained) {
      expect(controller.phase, RequestPhase.responded);
      expect(controller.response?.id, owner);
    }
  }

  for (final (index, row) in rows.indexed) {
    final value = row['reply'] as Reply;
    test(
      'controller row $index ${row["state"]}',
      () => exercise(
        prior: index >= 2,
        reply: (owner) => {...value, 'id': owner},
        expected: value['retained'] == true
            ? PrivateCloseOutcome.retainedResponse
            : PrivateCloseOutcome.released,
      ),
    );
  }
  for (final entry in mutations.entries) {
    test(
      'controller blocks malformed ${entry.key} despite local predecessor',
      () => exercise(
        prior: true,
        reply: (owner) {
          final value = <String, dynamic>{
            ...rows[2]['reply'] as Map,
            'id': owner,
          };
          entry.value(value);
          return value;
        },
        expected: PrivateCloseOutcome.failed,
      ),
    );
  }
  test(
    'controller blocks uncertain cleanup despite local predecessor',
    () => exercise(
      prior: true,
      reply: _failure,
      expected: PrivateCloseOutcome.failed,
    ),
  );
  test(
    'controller terminal retirement wins during pending abort',
    () => exercise(
      prior: true,
      reply: (owner) => {...rows[2]['reply'] as Map, 'id': owner},
      terminalDuringCancel: true,
      expected: PrivateCloseOutcome.released,
    ),
  );
  test(
    'controller initial missing retention cannot report release',
    () => exercise(
      prior: false,
      reply: (owner) => {'version': 1, 'id': owner, 'status': 'absent'},
      expected: PrivateCloseOutcome.failed,
    ),
  );
}
