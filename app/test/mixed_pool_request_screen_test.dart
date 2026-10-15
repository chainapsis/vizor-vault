import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/review.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/hold_to_approve.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/request_screen.dart';

import 'support/design_capture.dart';
import 'support/mixed_pool_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final brightness in Brightness.values) {
    for (final (width, scale) in [(390.0, 1.0), (320.0, 1.0), (320.0, 2.0)]) {
      final viewport = (
        name: '${width.toInt()}-${scale.toInt()}x-${brightness.name}',
        size: Size(width, width == 390 ? 844 : 740),
        textScale: scale,
        brightness: brightness,
      );
      testWidgets(
        'mixed payment review, deliberate approval and privacy ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport);
          final service = RecordingReviewScanService();
          final controller = RequestController(
            service,
            camera: RequestCamera(),
            waitForHiddenFrame: () async {},
          );
          addTearDown(controller.dispose);
          addTearDown(service.privacy.close);
          controller.selectProfile(ReviewScanProfile.mixedPoolV1);
          await controller.start();
          final id = controller.operationId!;
          final handle = controller.scanHandle!;
          controller.acceptCameraResult(
            id,
            handle,
            mixedPoolReviewFixture(handle),
          );
          final review = controller.review! as MixedPoolReview;
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: RequestScreen(
                  controller: controller,
                  onExit: controller.close,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Orchard input'), findsOneWidget);
          expect(find.text('Ironwood input'), findsOneWidget);
          expect(find.text('Cross-pool amounts are public'), findsOneWidget);
          expect(
            find.text(review.external['address'] as String),
            findsOneWidget,
          );
          expect(find.text(review.change['address'] as String), findsOneWidget);
          expect(find.text('0.00600000'), findsOneWidget);
          expect(find.text('0.00400000'), findsOneWidget);
          expect(find.text('0.00200000'), findsOneWidget);
          expect(find.text('0.00780000'), findsOneWidget);
          await _capture(tester, boundary, viewport, 'review', review);

          final balance = find.byKey(
            const ValueKey('mixed-pool-balance-details'),
          );
          await Scrollable.ensureVisible(
            tester.element(balance),
            alignment: 0.2,
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: balance,
              matching: find.text('Pool balance details'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('+0.00600000'), findsOneWidget);
          expect(find.text('−0.00580000'), findsOneWidget);
          expect(find.text('Orchard · Net out'), findsOneWidget);
          expect(find.text('Ironwood · Net in'), findsOneWidget);
          await Scrollable.ensureVisible(
            tester.element(find.text('Orchard · Net out')),
            alignment: 0.15,
          );
          await tester.pumpAndSettle();
          await _capture(tester, boundary, viewport, 'balances', review);

          final hold = find.byType(HoldToApprove);
          if (hold.hitTestable().evaluate().isEmpty) {
            await tester.scrollUntilVisible(hold, 400);
            await tester.pumpAndSettle();
          }
          expect(hold.hitTestable(), findsOneWidget);
          final rect = tester.getRect(hold);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(width));
          expect(rect.bottom, lessThanOrEqualTo(viewport.size.height));
          if (scale == 1) {
            expect(isInScrollableFlow(tester, hold), isFalse);
            expect(rect.center.dy, greaterThan(viewport.size.height * 0.65));
          }
          await tester.tap(hold);
          await tester.pump();
          expect(service.approvals, isEmpty);
          final gesture = await tester.startGesture(tester.getCenter(hold));
          await tester.pump(const Duration(milliseconds: 600));
          expect(service.approvals, isEmpty);
          await gesture.up();
          await tester.pumpAndSettle();
          expect(service.approvals, isEmpty);
          final deliberate = await tester.startGesture(tester.getCenter(hold));
          await tester.pump(const Duration(milliseconds: 1250));
          await deliberate.up();
          await tester.pumpAndSettle();
          expect(service.approvals, [id]);
          expect(controller.phase, RequestPhase.responded);
          expect(find.text('Signed response'), findsOneWidget);
          await _capture(tester, boundary, viewport, 'response', review);

          controller.onLifecycle(AppLifecycleState.paused);
          await tester.pump();
          expect(find.text('Request hidden'), findsOneWidget);
          expect(find.text(review.external['address'] as String), findsNothing);
          expect(controller.review, isNull);
          expect(controller.response, isNull);
          await controller.close();
          controller.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(controller.hasOwner, isFalse);
          expect(controller.canApprove, isFalse);
          expect(service.cancellations, [id]);
          expect(service.acknowledgements, [id]);
        },
      );
    }
  }
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey boundary,
  CaptureViewport viewport,
  String state,
  MixedPoolReview review,
) async {
  expect(tester.takeException(), isNull);
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await render.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final directory = Directory('../artifacts/flutter-captures/advanced-mixed');
    directory.createSync(recursive: true);
    final stem = '$state-${viewport.name}';
    final bytes = png!.buffer.asUint8List();
    File('${directory.path}/$stem.png').writeAsBytesSync(bytes);
    File('${directory.path}/$stem.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({
        'schema': 'seal.advanced-mixed-widget-capture.v1',
        'syntheticOnly': true,
        'state': state,
        'profile': MixedPoolReview.profileName,
        'viewport': {'width': viewport.size.width, 'height': viewport.size.height, 'textScale': viewport.textScale, 'brightness': viewport.brightness.name},
        'reviewSource': 'public entropy-zero core fixture in a test envelope',
        'responseSource': 'mock review service and synthetic QR matrix',
        'nativeSigningExecuted': false,
        'physicalAcceptance': false,
        'requestDigest': review.requestDigest,
        'reviewHash': review.reviewHash,
        'effectHash': review.effectHash,
        'imageBytes': bytes.length,
        'layoutExceptions': 0,
      })}\n',
    );
  });
}
