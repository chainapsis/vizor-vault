import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

Future<void> _complete(WidgetTester time, Future<void> work) async {
  var completed = false;
  Object? failure;
  work.then(
    (_) => completed = true,
    onError: (Object error) {
      failure = error;
      completed = true;
    },
  );
  for (var turn = 0; turn < 8 && !completed; turn++) {
    await time.pump(Duration.zero);
  }
  expect(failure, isNull);
  expect(completed, isTrue);
}

Future<void> _withOwner(
  WidgetTester time,
  Future<void> Function(
    WidgetTester,
    RecordingSharedSpendService,
    SharedRequestController,
  )
  check,
) async {
  final service = RecordingSharedSpendService(canonicalRound: true)
    ..installChannel();
  final controller = SharedRequestController(
    service,
    camera: RequestCamera(),
    expectedNetwork: SpendNetwork.testnet,
    waitForHiddenFrame: () async {},
  );
  try {
    await check(time, service, controller);
  } finally {
    await _complete(time, controller.close(terminal: true));
    controller.dispose();
    await _complete(time, service.dispose());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'review and response survive former deadlines and background until terminal close',
    (tester) async {
      await _withOwner(tester, (time, service, controller) async {
        await _complete(time, controller.start());
        final id = controller.operationId!;
        await time.pump(const Duration(hours: 1));
        service.emitProgress(id);
        expect(controller.phase, RequestPhase.scanning);
        service.emitScanReady(id);
        await time.pump();
        expect(controller.review, isNotNull);
        await time.pump(const Duration(hours: 1));
        controller.onLifecycle(AppLifecycleState.resumed);
        expect(controller.canApprove, isTrue);
        await _complete(time, controller.approve());
        expect(controller.phase, RequestPhase.responded);
        await time.pump(const Duration(hours: 1));
        controller.onLifecycle(AppLifecycleState.resumed);
        expect(controller.phase, RequestPhase.responded);
        controller.onLifecycle(AppLifecycleState.paused);
        await time.pump();
        expect(controller.phase, RequestPhase.responded);
        await _complete(time, controller.close(terminal: true));
        expect(controller.hasOwner, isFalse);
        expect(controller.response, isNull);
      });
    },
  );
  testWidgets(
    'redisplay before Done retains its owner across former deadlines',
    (tester) async {
      await _withOwner(tester, (time, service, controller) async {
        await _complete(time, controller.start());
        service.emitScanReady(controller.operationId!);
        await time.pump();
        expect(controller.canApprove, isTrue);
        await _complete(time, controller.approve());
        expect(controller.phase, RequestPhase.responded);
        await _complete(time, controller.hideResponse());
        expect(controller.hasOwner, isTrue);
        expect(controller.phase, RequestPhase.idle);
        await time.pump(const Duration(days: 1));
        expect(controller.canRedisplayResponse, isTrue);
        await _complete(time, controller.redisplayResponse());
        expect(controller.phase, RequestPhase.responded);
        expect(service.approvals, hasLength(1));
        expect(service.redisplays, hasLength(1));
        await _complete(time, controller.close(terminal: true));
        expect(service.terminated, hasLength(1));
        expect(controller.hasOwner, isFalse);
      });
    },
  );
}
