import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/qr_lifetime.dart';
import 'package:seal/data/spend_review.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/shared_request_controller.dart';

import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final shape in ['ordinary', 'linked', 'transparent']) {
    test(
      'untimed $shape review and response survive former deadlines but close on background',
      () async {
        final service = RecordingSharedSpendService(autoClose: false)
          ..installChannel();
        var now = Duration.zero;
        final controller = SharedRequestController(
          service,
          camera: RequestCamera(),
          now: () => now,
          expectedNetwork: SpendNetwork.testnet,
          waitForHiddenFrame: () async {},
        );
        try {
          await controller.start();
          final id = controller.operationId!;
          now += const Duration(hours: 1);
          service.emitProgress(id);
          expect(controller.phase, RequestPhase.scanning);
          service.emitScanReady(id);
          await _settle();
          switch (shape) {
            case 'ordinary':
              service.emitReview(id);
            case 'linked':
              service.emitLinkedTexReview(id);
            case 'transparent':
              service.emitTransparentOperationReview(id);
          }
          await _settle();
          expect(controller.review?.lifetime, isA<UntimedQrLifetime>());
          now += const Duration(hours: 1);
          controller.onLifecycle(AppLifecycleState.resumed);
          expect(controller.canApprove, isTrue);
          expect(controller.hasTimedBudget, isFalse);
          await controller.approve();
          expect(controller.phase, RequestPhase.responded);
          expect(controller.response?.lifetime, isA<UntimedQrLifetime>());
          now += const Duration(hours: 1);
          controller.onLifecycle(AppLifecycleState.resumed);
          expect(controller.phase, RequestPhase.responded);
          controller.onLifecycle(AppLifecycleState.paused);
          await _settle();
          await controller.close(terminal: true);
          expect(controller.hasOwner, isFalse);
          expect(controller.response, isNull);
        } finally {
          await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        }
      },
    );
  }

  test('untimed retained response keeps its logical owner and redisplays without a countdown', () async {
    final service = RecordingSharedSpendService(
      canonicalRound: true,
      autoClose: false,
    )..installChannel();
    var now = Duration.zero;
    final controller = SharedRequestController(
      service,
      camera: RequestCamera(),
      now: () => now,
      expectedNetwork: SpendNetwork.testnet,
      waitForHiddenFrame: () async {},
    );
    try {
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await _settle();
      expect(controller.canApprove, isTrue);
      await controller.approve();
      expect(controller.phase, RequestPhase.responded);
      await controller.hideResponse(completedNormally: true);
      expect(controller.hasOwner, isTrue);
      expect(controller.phase, RequestPhase.idle);
      now += const Duration(days: 1);
      expect(controller.canRedisplayResponse, isTrue);
      await controller.redisplayResponse();
      expect(controller.phase, RequestPhase.responded);
      expect(controller.hasTimedBudget, isFalse);
      expect(service.approvals, hasLength(1));
      expect(service.redisplays, hasLength(1));
      await controller.close(terminal: true);
      expect(service.terminated, hasLength(1));
      expect(controller.hasOwner, isFalse);
    } finally {
      await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    }
  });
}
