import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/native/generated/vault_native_status.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

enum _Point { scanningEvent, verifyingMethod, signingMethod }

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  Future<void> flush() async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<Map<String, Object?>> observe(
    VaultNativeStatus status,
    _Point point, {
    required bool numeric,
  }) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    service.transformReply = (method, reply) {
      final target = point == _Point.verifyingMethod
          ? 'acknowledgeSigningScanHidden'
          : point == _Point.signingMethod
          ? 'finishSharedSpend'
          : null;
      if (method == target) {
        throw PlatformException(
          code: numeric ? 'vault_native_status' : 'vault_${status.refusalName}',
          details: numeric ? {'nativeStatus': status.wireValue} : null,
        );
      }
      return reply;
    };
    service.installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
      expectedNetwork: SpendNetwork.testnet,
    );
    try {
      await controller.start();
      expect(controller.phase, RequestPhase.scanning);
      if (point == _Point.scanningEvent) {
        if (numeric) {
          service.emitNativeError(controller.operationId!, status.wireValue);
        } else {
          service.emitError(controller.operationId!, status.refusalName!);
        }
        await flush();
      } else {
        service.emitScanReady(controller.operationId!);
        await flush();
        if (point == _Point.signingMethod) {
          expect(controller.phase, RequestPhase.reviewing);
          await controller.acknowledgeRenderedReview(controller.review!);
          await controller.approve();
          await flush();
        }
      }
      return {
        'phase': controller.phase.name,
        'message': controller.message?.code.name,
        'copy': controller.message == null
            ? null
            : controllerMessageText(controller.message!),
        'supportCode': controller.responseFailureCode,
        'hasOwner': controller.hasOwner,
        'hasReview': controller.review != null,
        'cleanupFault': controller.hasCleanupFault,
        'approvals': service.approvals.length,
        'terminationCalls': service.terminated.length,
        'scanCancelCalls': service.cancelCalls.length,
        'reviewCancelCalls': service.cancelledReviews.length,
      };
    } finally {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    }
  }

  for (final status in VaultNativeStatus.values.where(
    (status) => status.refusalName != null,
  )) {
    for (final point in _Point.values) {
      test('${status.name} numeric refusal preserves ${point.name}', () async {
        final named = await observe(status, point, numeric: false);
        final numeric = await observe(status, point, numeric: true);
        debugPrint(
          jsonEncode({
            'status': status.wireValue,
            'point': point.name,
            'named': named,
            'numeric': numeric,
          }),
        );
        expect(numeric, named);
        // The existing credential admission decoder does not publish causes
        // 30/33 on a method error; post-admission events preserve them.
        final admitted =
            point != _Point.signingMethod ||
            !{
              VaultNativeStatus.mixedPurpose,
              VaultNativeStatus.pqTransparentNotOwned,
            }.contains(status);
        expect(
          numeric['supportCode'],
          admitted ? status.refusalName : 'shared_spend_unavailable',
        );
        expect(numeric['hasOwner'], isFalse);
        expect(numeric['hasReview'], isFalse);
        expect(numeric['approvals'], point == _Point.signingMethod ? 1 : 0);
      });
    }
  }
}
