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

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';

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
            'payment-batch' => (id) => _duplicateMember(
              service.defaultRoundReview(id),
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
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            darkTheme: buildAppTheme(Brightness.dark),
            themeMode: ThemeMode.system,
            home: RepaintBoundary(
              key: boundaryKey,
              child: SharedRequestScreen(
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
          expect(scope.labels, containsAll(['Account 0', 'Zcash testnet']));
        }

        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: switch (scenario) {
            'payment-single' => 'signing-round-single-ordinary',
            'payment-batch' => 'signing-round-two-member',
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
            'memberCount': scenario == 'payment-single' ? 1 : 2,
            'purpose': scenario == 'voting' ? 'voting_delegation' : 'payment',
            'nativeAuthenticationExecuted': false,
            'physicalDeviceTested': false,
            'capturePosition': 'initial viewport',
          },
        );
        final target = find.text(
          scenario == 'voting'
              ? 'Details for support'
              : 'Total leaving Account 0',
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
        final approval = tester
            .widget<SlideToApprove>(find.byType(SlideToApprove))
            .label;
        final semantics = tester.ensureSemantics();
        tester.semantics.tap(find.semantics.byLabel(approval));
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

Map<String, dynamic> _duplicateMember(Map<String, dynamic> source) {
  final content = Map<String, dynamic>.from(source['content'] as Map);
  final original = Map<String, dynamic>.from(
    (content['members'] as List).single as Map,
  );
  source
    ..['end_ordinal'] = 2
    ..['content'] = content;
  content
    ..['members'] = [
      {...original, 'global_ordinal': 0},
      {...original, 'global_ordinal': 1},
    ]
    ..['fee_zat'] = (content['fee_zat'] as int) * 2
    ..['total_leaving_zat'] = (content['total_leaving_zat'] as int) * 2
    ..['pools'] = [
      for (final value in content['pools'] as List)
        () {
          final pool = Map<String, dynamic>.from(value as Map);
          pool['input_zat'] = (pool['input_zat'] as int) * 2;
          pool['owned_output_zat'] = (pool['owned_output_zat'] as int) * 2;
          pool['external_output_zat'] =
              (pool['external_output_zat'] as int) * 2;
          pool['net_zat'] = (int.parse(pool['net_zat'] as String) * 2)
              .toString();
          return pool;
        }(),
    ];
  return source;
}
