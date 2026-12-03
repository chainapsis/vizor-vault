import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/vault_semantic_finders.dart';

class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final width in [320.0, 375.0]) {
      for (final scenario in ['payment', 'batch', 'shielding', 'voting']) {
        testWidgets('$scenario end spacing ${platform.name} $width', (
          tester,
        ) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          tester.view
            ..physicalSize = Size(width, 740)
            ..devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          late final RecordingSharedSpendService service;
          service = RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: switch (scenario) {
              'payment' => null,
              'batch' => (id) => repeatIndependentRoundMembers(
                service.defaultRoundReview(id),
                count: 2,
              ),
              'shielding' => (id) => shieldingRoundForDisplay(
                service.defaultRoundReview(id),
              ),
              'voting' => (id) => service.votingRoundReview(id),
              _ => throw StateError('Unknown review fixture'),
            },
          )..installChannel();
          final controller = SharedRequestController(
            service,
            expectedNetwork: SpendNetwork.testnet,
            waitForHiddenFrame: () async {},
            camera: _AllowedCamera(),
          );
          try {
            await controller.start();
            service.emitScanReady(controller.operationId!);
            await tester.pump();
            await tester.pump();
            expect(controller.phase, RequestPhase.reviewing);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light, platform: platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 24, bottom: 20),
                    viewPadding: const EdgeInsets.only(top: 24, bottom: 20),
                    disableAnimations: true,
                  ),
                  child: child!,
                ),
                home: SharedRequestScreen(
                  controller: controller,
                  accountName: AccountDisplayName.defaultAccount0,
                  walletName: 'Display fixture',
                  onExit: () async {},
                ),
              ),
            );
            await tester.pumpAndSettle();
            final viewport = find.byKey(
              const ValueKey('shared-request-scroll'),
            );
            final scroll = tester.state<ScrollableState>(
              find.descendant(of: viewport, matching: find.byType(Scrollable)),
            );
            expect(scroll.position.maxScrollExtent, greaterThan(0));
            scroll.position.jumpTo(scroll.position.maxScrollExtent);
            await tester.pumpAndSettle();
            final details = vaultControl(
              scenario == 'voting'
                  ? VaultSemanticIds.reviewDelegationDetails
                  : VaultSemanticIds.reviewTransactionDetails,
            );
            expect(details.hitTestable(), findsOneWidget);
            final gap =
                tester.getRect(viewport).bottom -
                tester.getRect(details).bottom;
            // Design ReviewScaffold uses StepScaffold's 40pt scroll end room.
            // Measure the last real control against its viewport, not a property.
            expect(gap, greaterThanOrEqualTo(40));
            expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
            expect(controller.phase, RequestPhase.reviewing);
            expect(service.approvalBindings, isEmpty);
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            var closed = false;
            final closing = controller.close().whenComplete(
              () => closed = true,
            );
            for (var frame = 0; frame < 20 && !closed; frame++) {
              await tester.pump(const Duration(milliseconds: 1));
            }
            expect(closed, isTrue);
            await closing;
            controller.dispose();
            await service.dispose();
          }
        });
      }
    }
  }
}
