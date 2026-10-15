import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/hold_to_approve.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/request_screen.dart';

import 'support/design_capture.dart';
import 'support/independent_batch_fakes.dart';
import 'support/multiple_recipient_fakes.dart';
import 'support/request_fakes.dart';

Map<String, List<double>> _visibleHeader(
  WidgetTester tester,
  CaptureViewport viewport,
  String title, {
  String closeLabel = 'Close request',
}) => {
  for (final (name, finder) in [
    ('title', find.text(title)),
    ('close', find.byTooltip(closeLabel)),
  ])
    name: () {
      expect(finder.hitTestable(), findsOneWidget);
      final rect = tester.getRect(finder);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(viewport.size.width));
      expect(rect.bottom, lessThanOrEqualTo(viewport.size.height));
      return [rect.left, rect.top, rect.right, rect.bottom];
    }(),
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final (profile, scenario, title) in const [
    (
      ReviewScanProfile.multipleRecipientV1,
      'haze-recipients',
      'Review recipients',
    ),
    (
      ReviewScanProfile.independentTransactionBatchV1,
      'haze-transactions',
      'Review transactions',
    ),
  ]) {
    for (final viewport in captureViewports) {
      testWidgets('$scenario review and response ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport);
        final service = RecordingReviewScanService();
        final controller = RequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: RequestCamera(),
        );
        final boundary = GlobalKey();
        addTearDown(controller.dispose);
        addTearDown(service.privacy.close);
        controller.selectProfile(profile);
        await controller.start();
        final id = controller.operationId!;
        final handle = controller.scanHandle!;
        final review = profile == ReviewScanProfile.multipleRecipientV1
            ? multipleRecipientReview(handle: handle)
            : (independentBatchReview()..['handle'] = handle);
        controller.acceptCameraResult(id, handle, review);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: RequestScreen(
                controller: controller,
                onExit: controller.close,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(find.text('More below'), findsNothing);
        expect(find.text('Discard request'), findsNothing);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-review',
          viewport: viewport,
          primaryControls: ['Close request', 'Hold to sign'],
          evidence: {
            'profile': profile.wireName,
            'renderPath':
                'production RequestScreen with public synthetic review',
            'nativeAuthenticationExecuted': false,
            'headerRects': _visibleHeader(tester, viewport, title),
          },
        );

        final hold = find.byType(HoldToApprove).hitTestable();
        await tester.scrollUntilVisible(hold, 240);
        await tester.pumpAndSettle();
        final control = find.byKey(const ValueKey('hold-to-approve-control'));
        final initialHoldSize = tester.getSize(control);
        await tester.tap(hold);
        await tester.pump();
        expect(service.approvals, isEmpty);
        final gesture = await tester.startGesture(tester.getCenter(hold));
        await tester.pump(const Duration(milliseconds: 600));
        expect(service.approvals, isEmpty);
        expect(tester.getSize(control), initialHoldSize);
        final controlRect = tester.getRect(control);
        final labelRect = tester.getRect(find.text('Release to cancel'));
        expect(labelRect.left - controlRect.left, greaterThanOrEqualTo(16));
        expect(controlRect.right - labelRect.right, greaterThanOrEqualTo(16));
        expect(labelRect.top - controlRect.top, greaterThanOrEqualTo(12));
        expect(controlRect.bottom - labelRect.bottom, greaterThanOrEqualTo(12));
        expect(controlRect.bottom, lessThanOrEqualTo(viewport.size.height));
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-hold',
          viewport: viewport,
          primaryControls: ['Release to cancel'],
          evidence: {
            'holdElapsedMs': 600,
            'requiredHoldMs': 1200,
            'headerRects': _visibleHeader(tester, viewport, title),
          },
        );
        await tester.pump(const Duration(milliseconds: 650));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(service.approvals, [id]);
        expect(controller.phase, RequestPhase.responded);
        expect(find.text('Signed response'), findsOneWidget);
        expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
        final player = tester.widget<QrFramePlayer>(find.byType(QrFramePlayer));
        expect(player.frames, isNotEmpty);
        expect(player.isClosed(), isFalse);
        expect(find.text(title), findsNothing);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-response',
          viewport: viewport,
          primaryControls: ['My wallet scanned it', 'Discard response'],
          evidence: {
            'profile': profile.wireName,
            'responseSource': 'public synthetic QR matrix fixture',
            'nativeSigningExecuted': false,
            'headerRects': _visibleHeader(
              tester,
              viewport,
              'Signed response',
              closeLabel: 'Hide signed response',
            ),
          },
        );

        final details = find
            .text(
              profile == ReviewScanProfile.independentTransactionBatchV1
                  ? 'Signed batch details'
                  : 'Signed payment details',
            )
            .hitTestable();
        await tester.scrollUntilVisible(details, 240);
        await tester.pumpAndSettle();
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(
          find.text('From Account\u00A00', skipOffstage: false),
          findsWidgets,
        );
        await tester.tap(details);
        await tester.pumpAndSettle();
        final acknowledged = find.text('My wallet scanned it').hitTestable();
        await tester.scrollUntilVisible(acknowledged, -240);
        await tester.pumpAndSettle();
        await tester.tap(acknowledged);
        await tester.pumpAndSettle();
        expect(controller.phase, RequestPhase.handoff);
        expect(controller.response, isNull);
        expect(find.byType(QrFramePlayer), findsNothing);
        expect(service.cancellations, [id]);
        expect(service.acknowledgements, [id]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
