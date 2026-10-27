import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

final class _PresentationEffects implements QrPresentationService {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final viewport in captureViewports) {
    for (final scenario in const [
      'payment-single',
      'payment-batch',
      'payment-forty',
      'voting',
    ]) {
      testWidgets('capture signing round $scenario at ${viewport.name}', (
        tester,
      ) async {
        late final RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: switch (scenario) {
            'payment-single' => null,
            'payment-batch' => (id) => repeatIndependentRoundMembers(
              service.defaultRoundReview(id),
              count: 2,
            ),
            'payment-forty' => (id) => repeatIndependentRoundMembers(
              service.defaultRoundReview(id),
              count: 40,
            ),
            'voting' => (id) => service.votingRoundReview(id),
            _ => throw StateError('unknown capture scenario'),
          },
        )..installChannel();
        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        service.presentationFrame = Map<String, dynamic>.from(
          (publicQr['frames'] as List).single as Map,
        );
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        final boundaryKey = GlobalKey();
        configureCaptureViewport(tester, viewport, safeArea: true);

        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        expect(controller.phase, RequestPhase.reviewing);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(Brightness.light),
              darkTheme: buildAppTheme(Brightness.dark),
              themeMode: ThemeMode.system,
              home: SharedRequestScreen(
                controller: controller,
                accountName: AccountDisplayName.defaultAccount0,
                presentationService: _PresentationEffects(),
                onExit: () async {},
              ),
            ),
          ),
        );
        await tester.pump();
        if (scenario == 'voting') {
          expect(find.text('Signing with'), findsNothing);
          final scope = tester.widget<HazeScopeLine>(
            find.byType(HazeScopeLine).first,
          );
          expect(scope.labels, ['Zcash testnet']);
          expect(find.text('Account 0'), findsOneWidget);
        }

        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: switch (scenario) {
            'payment-single' => 'signing-round-single-ordinary',
            'payment-batch' => 'signing-round-two-member',
            'payment-forty' => 'signing-round-forty-member',
            _ => 'signing-round-voting-delegation',
          },
          viewport: viewport,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Cancel request',
          ],
          evidence: {
            'renderPath': 'SharedRequestScreen canonical round review',
            'fixture': 'test/fixtures/spend_v2_review.json',
            'memberCount': scenario == 'payment-single'
                ? 1
                : scenario == 'payment-forty'
                ? 40
                : 2,
            'purpose': scenario == 'voting' ? 'voting_delegation' : 'payment',
            'nativeAuthenticationExecuted': false,
            'physicalDeviceTested': false,
            'capturePosition': 'initial viewport',
          },
        );
        final target = scenario == 'payment-forty'
            ? find.byKey(const ValueKey('round-recipient-39-0'))
            : scenario == 'payment-batch'
            ? find.text('Transaction details')
            : find.text(
                scenario == 'voting'
                    ? 'Delegation details'
                    : 'Total leaving Account\u00a00',
              );
        await tester.scrollUntilVisible(
          target,
          280,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: 'signing-round-$scenario-bottom',
          viewport: viewport,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Cancel request',
          ],
          evidence: {
            'renderPath': 'SharedRequestScreen canonical round review',
            'capturePosition': 'decision facts',
            'syntheticOnly': true,
          },
        );
        if (scenario == 'payment-forty' || scenario == 'payment-batch') {
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          if (scenario == 'payment-batch') {
            await tester.tap(details);
            await tester.pumpAndSettle();
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundaryKey,
            scenario: 'signing-round-$scenario-details',
            viewport: viewport,
            primaryControls: scenario == 'payment-batch'
                ? const ['Close']
                : const ['Cancel request'],
            evidence: {
              'syntheticOnly': true,
              'capturePosition': scenario == 'payment-batch'
                  ? 'transaction mechanics sheet'
                  : 'end of the open recipient list',
            },
          );
          if (scenario == 'payment-batch') {
            await tester.tap(vaultControl(VaultSemanticIds.actionClose));
            await tester.pumpAndSettle();
          }
        }
        final semantics = tester.ensureSemantics();
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        await tester.pumpAndSettle();
        expect(controller.phase, RequestPhase.responded);
        expect(service.approvalBindings, hasLength(1));
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          ),
          findsOneWidget,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: 'signing-round-$scenario-response',
          viewport: viewport,
          primaryControls: const ['Done'],
          evidence: const {
            'renderPath': 'SharedRequestScreen canonical round response',
            'qrIllustration': 'repeated frozen public ordinary QR; not a generated round response',
            'nativeAuthenticationExecuted': false,
          },
        );
        semantics.dispose();
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final closing = controller.close().whenComplete(() => closed = true);
        for (var frame = 0; frame < 20 && !closed; frame++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(closed, isTrue);
        await closing;
        controller.dispose();
        await service.dispose();
      });
    }
  }
}
