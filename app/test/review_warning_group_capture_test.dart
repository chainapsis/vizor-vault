import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/design_capture.dart';
import 'support/payment_round_test_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

class _Camera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

Map<String, dynamic> _review(String scenario) {
  Object? native(Object? value) {
    if (value is List && value.isNotEmpty && value.every((b) => b is int)) {
      return value
          .cast<int>()
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    if (value is List) return value.map(native).toList();
    if (value is Map) {
      return {
        for (final e in value.entries)
          switch (e.key) {
            'receiver' => 'receiver_hex',
            'memo' => 'memo_hex',
            final k => k,
          }: native(
            e.value,
          ),
      };
    }
    return value;
  }

  final base = jsonDecode(
    File('../fixtures/app/signing_round_schema2_review.json')
        .readAsStringSync(),
  ) as Map;
  return {
    for (final e in spendReviewFields(scenario).entries) e.key: native(e.value),
    'scope': {'kind': 'single'},
    'review_hash': base['content']['members'][0]['review']['review_hash'],
  };
}

// Public presentation projections force both warning flags without claiming
// native admission. Opaque variants retain coherent dummy-action counts.
Map<String, dynamic> _round(
  String scenario,
  String id,
  RecordingSharedSpendService service,
) {
  final file = switch (scenario) {
    'sapling-consolidation' => 'sapling-consolidation.json',
    'sapling-move' => 'sapling-self.json',
    'sapling-payment' => 'payments/external-ironwood.json',
    'orchard-move' =>
      'output-roles/orchard-to-ironwood-mainnet.native-review.json',
    'orchard-opaque' =>
      'output-roles/orchard-to-ironwood-mainnet.native-review.json',
    _ => null,
  };
  var result = file == null
      ? service.defaultRoundReview(id)
      : file.startsWith('output-roles/')
      ? syntheticHistoricalPaymentRound(file)
      : currentPaymentRound(file);
  result = jsonDecode(jsonEncode(result)) as Map<String, dynamic>;
  if (scenario.startsWith('internal')) {
    result = internalMoveRoundMembersForDisplay(
      result,
      count: scenario.endsWith('batch') ? 2 : 1,
    );
  } else if (scenario.startsWith('shielding')) {
    result = shieldingRoundMembersForDisplay(
      result,
      count: scenario.endsWith('batch') ? 2 : 1,
    );
  } else if (scenario.startsWith('batch')) {
    result = repeatIndependentRoundMembers(result, count: 2);
  }
  result = jsonDecode(jsonEncode(result)) as Map<String, dynamic>;
  result['operation_id'] = id;
  result['review_binding'] = sharedSpendFixtureHandle;
  final content = result['content'] as Map;
  content['fee_above_standard'] = true;
  content['change_index_unusual'] = true;
  for (final member in content['members'] as List) {
    if (scenario.endsWith('opaque')) {
      member['review']['opaque_zero_outputs'] = [
        {'pool': 'ironwood', 'count': 1},
      ];
      if (scenario != 'shielding-opaque') {
        for (final count in member['review']['action_counts'] as List) {
          if (count['pool'] == 'ironwood') {
            final index = count['actions'] as int;
            final inputs = member['review']['inputs'] as List;
            inputs.add({
              ...Map<String, dynamic>.from(inputs.first as Map),
              'pool': 'ironwood',
              'action_index': index,
              'value_zat': 0,
              'authorization': 'preauthorized_dummy',
              'nullifier': '77' * 32,
              'randomized_key': '78' * 32,
              'address_source': 'standard',
            });
            count['actions'] += 1;
          }
        }
        member['review']['resource_usage']['total_actions'] += 1;
      }
    }
    member['change_index_unusual'] = true;
    member['review']['fee_above_standard'] = true;
    member['review']['change_index_unusual'] = true;
  }
  return result;
}

Future<void> _fixtureNetwork(int network) async {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final epoch = signerNetworkState.epoch + 1;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method != 'networkState') throw MissingPluginException();
    return {'version': 1, 'network': network, 'epoch': epoch};
  });
  await verifyNativeSignerNetwork();
  messenger.setMockMethodCallHandler(channel, null);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final viewport in captureViewports) {
    for (final scenario in [
      'ordinary',
      'transparent',
      'multi-recipient',
      'batch-payments',
      'batch-transparent',
      'internal-single',
      'internal-batch',
      'shielding-single',
      'shielding-batch',
      'shielding-opaque',
      'internal-opaque',
      'sapling-consolidation',
      'sapling-move',
      'sapling-payment',
      'orchard-move',
      'orchard-opaque',
    ]) {
      testWidgets(
        'decision warnings and type-free Details $scenario ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          await _fixtureNetwork(scenario.startsWith('orchard') ? 1 : 2);
          addTearDown(() => _fixtureNetwork(2));
          final service = RecordingSharedSpendService(
            review: _review(
              scenario == 'transparent' || scenario == 'batch-transparent'
                  ? 'transparent-output'
                  : scenario == 'multi-recipient'
                  ? 'three-mixed-recipients'
                  : 'ordinary',
            ),
            canonicalRound: true,
          )..installChannel();
          final source = _round(scenario, 'ab' * 32, service);
          NativeSigningRoundReview.fromNative(
            source,
            expectedBinding: sharedSpendFixtureHandle,
          );
          service.roundReviewOverride = source;
          final controller = SharedRequestController(
            service,
            expectedNetwork: scenario.startsWith('orchard')
                ? SpendNetwork.mainnet
                : SpendNetwork.testnet,
            camera: _Camera(),
            waitForHiddenFrame: () async {},
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await controller.close(terminal: true);
            controller.dispose();
            await service.dispose();
          });
          await controller.start();
          source['operation_id'] = controller.operationId!;
          service.emitScanReady(controller.operationId!);
          await tester.pump();
          await tester.pump();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: SharedRequestScreen(
                  controller: controller,
                  walletName: 'Vault 1',
                  onExit: () async {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final frozen = controller.review;
          expect(
            frozen,
            isA<SharedRoundReviewReady>(),
            reason: '${controller.phase} ${controller.message?.code}',
          );
          final round = (frozen! as SharedRoundReviewReady).review;
          expect(round.feeAboveStandard, isTrue);
          expect(round.changeIndexUnusual, isTrue);
          expect(find.text('Type'), findsNothing);
          for (final warningType in [
            NetworkFeeWarning,
            ChangeIndexUnusualWarning,
          ]) {
            final warning = find.byType(warningType);
            expect(warning, findsOneWidget);
            final group = find
                .ancestor(
                  of: warning,
                  matching: find.byType(ReviewFactWithWarning),
                )
                .first;
            expect(group, findsOneWidget);
            final card = find
                .ancestor(of: group, matching: find.byType(GroupCard))
                .first;
            expect(
              tester.widget<GroupCard>(card).children,
              contains(tester.widget<ReviewFactWithWarning>(group)),
            );
          }
          Future<void> shot(String state) => captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-$state',
            viewport: viewport,
            primaryControls: state.startsWith('details')
                ? [
                    find.text('Back to review').evaluate().isNotEmpty
                        ? 'Back to review'
                        : 'Close',
                  ]
                : [
                    tester
                        .widget<SlideToApprove>(find.byType(SlideToApprove))
                        .label,
                    'Transaction details',
                  ],
            evidence: const {
              'actualControllerFlow': true,
              'nativeFlags':
                  'fee_above_standard=true; change_index_unusual=true',
              'presentationOnly': true,
              'nativeAdmissionExecuted': false,
            },
          );
          await shot('review-top');
          for (final (label, type) in [
            ('fee', NetworkFeeWarning),
            ('change', ChangeIndexUnusualWarning),
          ]) {
            await tester.ensureVisible(find.byType(type));
            await tester.pumpAndSettle();
            expect(find.byType(type).hitTestable(), findsOneWidget);
            await shot('review-$label');
          }
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          expect(details.hitTestable(), findsOneWidget);
          await shot('review-end');
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.text('Type'), findsNothing);
          expect(find.byType(NetworkFeeWarning), findsNothing);
          expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
          expect(find.byType(SlideToApprove).hitTestable(), findsNothing);
          await shot('details-top');
          final scroll = tester.state<ScrollableState>(
            find.byType(Scrollable).last,
          );
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          await shot('details-end');
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          await tester.pumpAndSettle();
          expect(controller.review, same(frozen));
          expect(service.approvals, isEmpty);
        },
      );
    }
  }
}
