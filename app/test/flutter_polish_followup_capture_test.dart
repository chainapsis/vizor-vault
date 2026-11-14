import 'package:vault/ui/shared_scan_layout.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/request_phase.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';

final class _AllowedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => true;
}

const _viewports = <CaptureViewport>[
  (
    name: '390-light',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '390-dark',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320-large-text',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '360-tall-safe-area',
    size: Size(360, 800),
    textScale: 1,
    brightness: Brightness.light,
  ),
];

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final viewport in _viewports) {
    testWidgets('scan preview is centered in ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      await controller.start();
      expect(controller.phase, RequestPhase.scanning);

      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport.brightness),
            home: SharedRequestScreen(
              controller: controller,
              cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
              onExit: () async {},
            ),
          ),
        ),
      );
      await tester.pump();

      final preview = tester.getRect(
        find.byKey(const ValueKey('scan-viewport-square')),
      );
      final appBar = tester.getRect(find.byType(AppBar));
      final cancel = tester.getRect(find.byTooltip('Cancel scan'));
      final bodyBottom = viewport.size.height - tester.view.padding.bottom;
      final usableCenter = (appBar.bottom + bodyBottom) / 2;
      expect(preview.top, greaterThan(appBar.bottom));
      expect(preview.bottom, lessThanOrEqualTo(bodyBottom));
      expect(cancel.bottom, lessThanOrEqualTo(appBar.bottom));
      if (viewport.textScale == 1) {
        expect(
          (tester.getRect(find.byType(SharedScanViewport)).center.dy -
                  usableCenter)
              .abs(),
          lessThan(48),
          reason: 'The complete scan viewport stays centered in the body below the header.',
        );
      }
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);

      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'flutter-polish-scan',
        viewport: viewport,
        primaryControls: const ['Cancel scan'],
        evidence: {
          'cameraRect': {
            'left': preview.left,
            'top': preview.top,
            'width': preview.width,
            'height': preview.height,
          },
          'usableVerticalCenter': usableCenter,
          'cameraVerticalCenter': preview.center.dy,
          'cameraInputPolicyChanged': false,
        },
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
  }
}
