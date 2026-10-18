import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/camera_service.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/shared_request_controller.dart';
import 'package:seal/ui/shared_request_screen.dart';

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
    for (final memberCount in [1, 2]) {
      testWidgets(
        'capture signing round $memberCount member at ${viewport.name}',
        (tester) async {
          late final RecordingSharedSpendService service;
          service = RecordingSharedSpendService(
            canonicalRound: true,
            roundReviewBuilder: memberCount == 1
                ? null
                : (id) => _duplicateMember(service.defaultRoundReview(id)),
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
            scenario: memberCount == 1
                ? 'signing-round-single-ordinary'
                : 'signing-round-two-member',
            viewport: viewport,
            primaryControls: const ['Slide to sign', 'Cancel request'],
            evidence: {
              'renderPath': 'SharedRequestScreen canonical round review',
              'fixture': 'test/fixtures/spend_v2_review.json',
              'memberCount': memberCount,
              'nativeAuthenticationExecuted': false,
              'physicalDeviceTested': false,
              'capturePosition': 'initial viewport',
            },
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await controller.close();
          controller.dispose();
          await service.dispose();
        },
      );
    }
  }
}

Map<String, dynamic> _duplicateMember(Map<String, dynamic> source) {
  final original = Map<String, dynamic>.from(
    (source['members'] as List).single as Map,
  );
  source
    ..['end_ordinal'] = 2
    ..['members'] = [
      {...original, 'global_ordinal': 0},
      {...original, 'global_ordinal': 1},
    ]
    ..['fee_zat'] = (source['fee_zat'] as int) * 2
    ..['total_leaving_zat'] = (source['total_leaving_zat'] as int) * 2
    ..['pools'] = [
      for (final value in source['pools'] as List)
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
