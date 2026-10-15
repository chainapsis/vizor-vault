import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haze/data/review.dart';
import 'package:haze/data/review_scan_service.dart';
import 'package:haze/ui/app_theme.dart';
import 'package:haze/ui/haze_components.dart';
import 'package:haze/ui/hold_to_approve.dart';
import 'package:haze/ui/request_controller.dart';
import 'package:haze/ui/mixed_pool_payment_review.dart';
import 'package:haze/ui/request_screen.dart';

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
          expect(find.text('Review payment'), findsOneWidget);
          expect(find.text('Orchard input'), findsOneWidget);
          expect(find.text('Ironwood input'), findsOneWidget);
          expect(find.text('Cross-pool amount is public'), findsOneWidget);
          expect(
            _chunked(review.external['address'] as String),
            findsOneWidget,
          );
          expect(_chunked(review.change['address'] as String), findsOneWidget);
          expect(find.text('0.00600000 ZEC'), findsOneWidget);
          expect(find.text('0.00400000 ZEC'), findsOneWidget);
          expect(find.text('0.01000000 ZEC'), findsOneWidget);
          expect(find.text('0.00020000 ZEC'), findsOneWidget);
          expect(find.text('0.00780000 ZEC'), findsOneWidget);
          expect(
            tester
                .widget<Text>(
                  find.byKey(const ValueKey('mixed-pool-recipient-amount')),
                )
                .semanticsLabel,
            '0.00200000 ZEC',
          );
          await _capture(tester, boundary, viewport, 'review', review);

          await _expandMovement(tester);
          expect(find.text('Leaves Orchard'), findsOneWidget);
          expect(find.text('Enters Ironwood'), findsOneWidget);
          expect(find.text('Difference, paid as fee'), findsOneWidget);
          expect(find.text('0.00580000 ZEC'), findsOneWidget);
          final body = tester.getRect(find.byType(MixedPoolPaymentReview));
          for (final pool in ['orchard', 'ironwood', 'fee']) {
            final row = find.byKey(ValueKey('mixed-pool-movement-$pool'));
            expect(tester.getRect(row).left, body.left);
            expect(tester.getRect(row).right, body.right);
            final amount = find.descendant(
              of: row,
              matching: find.byType(HazeAmountText),
            );
            if (scale == 1) {
              expect(tester.getRect(amount).right, closeTo(body.right, 0.5));
            } else {
              expect(tester.getRect(amount).left, body.left);
            }
          }
          await Scrollable.ensureVisible(
            tester.element(find.text('Leaves Orchard')),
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
          expect(_chunked(review.external['address'] as String), findsNothing);
          expect(find.byType(MixedPoolPaymentReview), findsNothing);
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

  testWidgets('mixed review body uses the shared payment review vocabulary', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final (review, controller) = await _pumpReview(
      tester,
      const Size(390, 844),
      1,
    );
    expect(find.text('Review payment'), findsOneWidget);
    expect(find.text('Review mixed-pool payment'), findsNothing);
    for (final label in MixedPoolPaymentReview.scopeLabels) {
      final matches = find.text(label);
      expect(matches, findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(MixedPoolPaymentReview),
          matching: matches,
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('expanded-review-decision-dock')),
          matching: matches,
        ),
        findsOneWidget,
      );
    }
    expect(find.text('1 transaction'), findsNothing);
    expect(find.text('2 input pools'), findsNothing);
    expect(
      find.text(
        '0.00600000 ZEC leaves Orchard in this transaction. '
        'It is not the recipient payment.',
      ),
      findsOneWidget,
    );
    expect(find.text('From Account\u00a00'), findsOneWidget);
    expect(find.text('Selected input'), findsOneWidget);
    expect(find.text('To recipient'), findsOneWidget);
    expect(find.text('Recipient receives'), findsNothing);
    expect(find.text('Recipient output · Ironwood'), findsOneWidget);
    expect(find.text('Change output · Ironwood'), findsOneWidget);
    expect(find.text('Returns to Account 0'), findsOneWidget);

    final orchard = find.byKey(const ValueKey('mixed-pool-input-orchard'));
    final ironwood = find.byKey(const ValueKey('mixed-pool-input-ironwood'));
    expect(
      find.descendant(of: orchard, matching: find.text('Public')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: ironwood, matching: find.text('Public')),
      findsNothing,
    );
    expect(
      tester.getRect(find.text('Public')).left,
      greaterThan(tester.getRect(find.text('Orchard input')).right),
    );
    expect(
      find.bySemanticsLabel(RegExp(r'^Orchard input, net amount public\n')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('Recipient address, ${review.external['address']}'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('0.00200000 ZEC'), findsOneWidget);

    final onSurface = Theme.of(
      tester.element(find.byType(MixedPoolPaymentReview)),
    ).colorScheme.onSurface;
    for (final key in [
      'mixed-pool-network-fee',
      'mixed-pool-change-retained',
    ]) {
      final amount = tester.widget<HazeAmountText>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(HazeAmountText),
        ),
      );
      expect(amount.style?.color, onSurface);
    }

    final details = find.byKey(const ValueKey('mixed-pool-request-details'));
    await Scrollable.ensureVisible(tester.element(details), alignment: 0.2);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: details, matching: find.text('Request details')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Orchard value balance'), findsOneWidget);
    expect(find.text('+0.00600000 ZEC'), findsOneWidget);
    expect(find.text('Ironwood value balance'), findsOneWidget);
    expect(find.text('\u22120.00580000 ZEC'), findsOneWidget);
    semantics.dispose();
    await _close(tester, controller);
  });

  testWidgets('ordinary text keeps the total only in the compact dock', (
    tester,
  ) async {
    final (_, controller) = await _pumpReview(tester, const Size(390, 844), 1);
    final total = find.text('Total leaving Account\u00A00');
    expect(total, findsOneWidget);
    expect(isInScrollableFlow(tester, total), isFalse);
    final dock = find.byKey(const ValueKey('expanded-review-decision-dock'));
    expect(find.descendant(of: dock, matching: total), findsOneWidget);
    expect(
      find.descendant(of: dock, matching: find.byType(HoldToApprove)),
      findsOneWidget,
    );
    expect(find.text('Includes 0.00020000 ZEC network fee'), findsOneWidget);
    expect(find.text('Includes the network fee.'), findsNothing);
    expect(
      find.byKey(const ValueKey('expanded-review-decision-flow')),
      findsNothing,
    );
    await _close(tester, controller);
  });

  testWidgets(
    'large text keeps the exact total and fee in the body with the hold alone',
    (tester) async {
      final (_, controller) = await _pumpReview(
        tester,
        const Size(320, 740),
        2,
      );
      final dock = find.byKey(const ValueKey('expanded-review-decision-dock'));
      expect(
        find.descendant(of: dock, matching: find.byType(HoldToApprove)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dock, matching: find.byType(Text)),
        findsOneWidget,
      );
      final flow = find.byKey(const ValueKey('expanded-review-decision-flow'));
      await tester.scrollUntilVisible(flow, 300);
      final total = find.text('Total leaving Account\u00A00');
      expect(total, findsOneWidget);
      expect(isInScrollableFlow(tester, total), isTrue);
      expect(find.descendant(of: flow, matching: total), findsOneWidget);
      expect(find.text('0.00220000 ZEC'), findsOneWidget);
      final fee = find.text('Includes 0.00020000 ZEC network fee');
      expect(fee, findsOneWidget);
      expect(isInScrollableFlow(tester, fee), isTrue);
      expect(
        find.descendant(
          of: find.byType(MixedPoolPaymentReview),
          matching: total,
        ),
        findsNothing,
      );
      await _close(tester, controller);
    },
  );
}

Finder _chunked(String value) => find.byWidgetPredicate(
  (widget) => widget is HazeChunkedValue && widget.value == value,
);

Future<void> _expandMovement(WidgetTester tester) async {
  final movement = find.byKey(const ValueKey('mixed-pool-movement'));
  await Scrollable.ensureVisible(tester.element(movement), alignment: 0.2);
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(of: movement, matching: find.text('Pool movement')),
  );
  await tester.pumpAndSettle();
}

Future<(MixedPoolReview, RequestController)> _pumpReview(
  WidgetTester tester,
  Size size,
  double scale,
) async {
  configureCaptureViewport(tester, (
    name: 'focused',
    size: size,
    textScale: scale,
    brightness: Brightness.light,
  ));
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
  controller.acceptCameraResult(
    controller.operationId!,
    controller.scanHandle!,
    mixedPoolReviewFixture(controller.scanHandle!),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: RequestScreen(controller: controller, onExit: controller.close),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  return (controller.review! as MixedPoolReview, controller);
}

Future<void> _close(WidgetTester tester, RequestController controller) async {
  await controller.close();
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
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
