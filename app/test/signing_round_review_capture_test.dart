import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/camera_service.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/shared_request_controller.dart';
import 'package:seal/ui/shared_request_screen.dart';
import 'package:seal/ui/slide_to_approve.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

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
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        final boundaryKey = GlobalKey();
        configureCaptureViewport(tester, viewport);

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
                onExit: () async {},
              ),
            ),
          ),
        );
        await tester.pump();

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
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.close();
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
