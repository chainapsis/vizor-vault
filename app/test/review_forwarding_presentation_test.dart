import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final corpus = independentAdapterCorpus('ordinary-send-review.json');
  final cases = (corpus['cases'] as List).cast<Map<String, dynamic>>();

  Future<Map<String, Object?>> observe(
    String caseId, {
    required bool forward,
  }) async {
    final review =
        cases.singleWhere((entry) => entry['id'] == caseId)['review']
            as Map<String, dynamic>;
    final service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (_) => review,
    );
    service.transformReply = (method, reply) {
      if (method != 'acknowledgeSigningScanHidden') return reply;
      if (!forward) throw PlatformException(code: 'vault_native');
      return {...reply as Map, 'binding': review['review_binding']};
    };
    service.installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: _AllowedCamera(),
      expectedNetwork: SpendNetwork.mainnet,
    );
    try {
      await controller.start();
      service.emitScanReady(controller.operationId!);
      for (var i = 0; i < 30; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      return {
        'phase': controller.phase.name,
        'message': controller.message?.code.name,
        'supportCode': controller.responseFailureCode,
        'hasOwner': controller.hasOwner,
        'hasReview': controller.review != null,
        'approvals': service.approvals.length,
        'terminationCalls': service.terminated.length,
        'scanCancelCalls': service.cancelCalls.length,
      };
    } finally {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    }
  }

  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  const caseId = 'wrong_member_schema';
  test('$caseId forwarding preserves the visible terminal outcome', () async {
    final nativeRejection = await observe(caseId, forward: false);
    final downstreamRejection = await observe(caseId, forward: true);
    debugPrint(
      jsonEncode({
        'case': 'ordinary-send/$caseId',
        'native': nativeRejection,
        'forwarded': downstreamRejection,
      }),
    );
    expect(downstreamRejection, nativeRejection);
  });
  // Rust's strict readback owns the aggregate fee flag (producer row 09), so
  // native refuses this review and Dart does not re-derive the flag.
  test(
    'conflicting_fee_flag native refusal shows the terminal outcome',
    () async {
      final refusal = await observe('conflicting_fee_flag', forward: false);
      expect(refusal, await observe(caseId, forward: false));
      expect(refusal['hasReview'], isFalse);
      expect(refusal['approvals'], 0);
    },
  );
}
