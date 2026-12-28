import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/vault_semantic_finders.dart';

final class _AllowedCamera implements CameraPermissionClient {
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

  for (final viewport in [
    ..._viewports,
    ...remainingScreenViewports.where((item) => !item.name.startsWith('375')),
  ]) {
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
      final card = tester.getRect(
        find.byKey(const ValueKey('scan-modal-card')),
      );
      final heading = tester.getRect(find.text(ScreenCopy.scanARequest));
      final status = tester.getRect(
        find.byKey(const ValueKey('scan-status-scroll')),
      );
      final cancelFinder = vaultControl(VaultSemanticIds.requestCancel);
      final cancel = tester.getRect(cancelFinder);
      expect(card.size, viewport.size);
      expect(heading.center.dy, closeTo(preview.center.dy, .5));
      // Without a request caption, the status area runs down to Cancel.
      expect(status.bottom, closeTo(cancel.top - 16, .5));
      expect(status.top, greaterThan(preview.bottom));
      expect(cancel.height, greaterThanOrEqualTo(48));
      expect(preview.top, greaterThan(card.top));
      expect(preview.bottom, lessThanOrEqualTo(card.bottom));
      expect(cancel.bottom, lessThanOrEqualTo(card.bottom));
      expect(cancel.top, greaterThan(preview.bottom));
      if (viewport.textScale == 1) {
        expect(preview.center.dy, closeTo(card.center.dy, 1));
        expect(preview.width, closeTo(viewport.size.width * .65, 1));
      }
      await tester.ensureVisible(cancelFinder);
      await tester.pump();
      expect(cancelFinder.hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);

      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'flutter-polish-scan',
        viewport: viewport,
        primaryControls: const ['Cancel'],
        evidence: {
          'cameraRect': {
            'left': preview.left,
            'top': preview.top,
            'width': preview.width,
            'height': preview.height,
          },
          'usableVerticalCenter': card.center.dy,
          'cameraVerticalCenter': preview.center.dy,
          'cameraInputPolicyChanged': false,
        },
      );
      service.emitProgress(
        controller.operationId!,
        uniqueFragments: 24,
        expectedFragments: 29,
      );
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.receivingRequest(82)), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const ValueKey('scan-viewport-square'))),
        preview,
      );
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'flutter-polish-scan-receiving',
        viewport: viewport,
        primaryControls: const ['Cancel'],
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
  }
}
