import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/review.dart';
import 'package:haze/data/review_scan_service.dart';
import 'package:haze/ui/app_theme.dart';
import 'package:haze/ui/hold_to_approve.dart';
import 'package:haze/ui/haze_components.dart';
import 'package:haze/ui/linked_tex_payment_review.dart';
import 'package:haze/ui/request_controller.dart';
import 'package:haze/ui/request_screen.dart';

import 'support/design_capture.dart';
import 'support/linked_tex_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final brightness in Brightness.values) {
    for (final (width, scale) in [(390.0, 1.0), (320.0, 2.0)]) {
      testWidgets(
        'linked payment, both fees and deliberate approval at $width/$scale/$brightness',
        (tester) async {
          final viewport = (
            name: 'linked-${width.toInt()}-$scale-${brightness.name}',
            size: Size(width, 844),
            textScale: scale,
            brightness: brightness,
          );
          configureCaptureViewport(tester, viewport);
          final captureKey = GlobalKey();
          final service = RecordingReviewScanService();
          final controller = RequestController(
            service,
            camera: RequestCamera(),
            waitForHiddenFrame: () async {},
          );
          addTearDown(controller.dispose);
          addTearDown(service.privacy.close);
          controller.selectProfile(ReviewScanProfile.linkedTexV1);
          await controller.start();
          final id = controller.operationId!;
          controller.acceptCameraResult(
            id,
            controller.scanHandle!,
            linkedTexReviewFixture(controller.scanHandle),
          );
          final review = controller.review! as LinkedTexReview;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: RepaintBoundary(
                key: captureKey,
                child: RequestScreen(
                  controller: controller,
                  onExit: controller.close,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final semantics = tester.ensureSemantics();
          final explanation = find.text('One payment, two transactions');
          await Scrollable.ensureVisible(tester.element(explanation));
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(explanation).label,
            'One payment, two transactions',
          );
          semantics.dispose();
          await tester.drag(find.byType(ListView), const Offset(0, 2000));
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: captureKey,
            scenario: 'linked-tex-review-top',
            viewport: viewport,
            primaryControls: ['Hold to sign'],
            evidence: const {'syntheticOnly': true, 'nativeRuntime': false},
          );
          for (final label in [
            'Review TEX payment',
            'This payment is public',
            'One payment, two transactions',
            '1. Fund temporary address',
            '2. Pay TEX recipient',
            'Funding fee',
            'Payment fee',
            '0.00015000 ZEC',
            '0.00010000 ZEC',
            '0.00075000 ZEC',
          ]) {
            expect(find.text(label), findsWidgets);
          }
          expect(
            find.descendant(
              of: find.byType(LinkedTexPaymentReview),
              matching: find.text('Total leaving Account\u00A00'),
            ),
            findsOneWidget,
          );
          final recipient = find.byWidgetPredicate(
            (widget) =>
                widget is HazeChunkedValue &&
                widget.value == review.recipientTexAddress,
          );
          expect(recipient, findsOneWidget);
          await Scrollable.ensureVisible(
            tester.element(recipient),
            alignment: 0.25,
          );
          await tester.pumpAndSettle();
          expect(recipient.hitTestable(), findsOneWidget);
          final recipientText = tester.widget<Text>(
            find.descendant(of: recipient, matching: find.byType(Text)),
          );
          expect(recipientText.semanticsLabel, review.recipientTexAddress);
          await captureDesignSurface(
            tester,
            boundaryKey: captureKey,
            scenario: 'linked-tex-review-recipient',
            viewport: viewport,
            primaryControls: ['Hold to sign'],
            evidence: const {'syntheticOnly': true, 'nativeRuntime': false},
          );
          final hold = find.byType(HoldToApprove);
          if (hold.hitTestable().evaluate().isEmpty) {
            await tester.scrollUntilVisible(hold, 400);
            await tester.pumpAndSettle();
          }
          expect(hold.hitTestable(), findsOneWidget);
          await tester.tap(hold);
          await tester.pumpAndSettle();
          expect(service.approvals, isEmpty);
          final interrupted = await tester.startGesture(tester.getCenter(hold));
          await tester.pump(const Duration(milliseconds: 600));
          await interrupted.up();
          await tester.pumpAndSettle();
          expect(service.approvals, isEmpty);
          final deliberate = await tester.startGesture(tester.getCenter(hold));
          await tester.pump(const Duration(milliseconds: 1250));
          await deliberate.up();
          await tester.pumpAndSettle();
          expect(service.approvals, [id]);
          expect(controller.phase, RequestPhase.responded);
          expect(find.text('2 linked signed transactions'), findsOneWidget);
          controller.onLifecycle(AppLifecycleState.paused);
          await tester.pump();
          expect(find.text('Request hidden'), findsOneWidget);
          expect(recipient, findsNothing);
          await controller.close();
        },
      );
    }
  }
}
