import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/design_tokens.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/data/signing_response_display.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/hold_to_approve.dart';
import 'package:seal/ui/qr_camera.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/request_screen.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final (name, path) in [
      ('Geist', 'assets/fonts/Geist-Regular.ttf'),
      ('Geist Mono', 'assets/fonts/GeistMono-Regular.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
    ]) {
      await (FontLoader(name)..addFont(rootBundle.load(path))).load();
    }
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final (size, scale, brightness, reducedMotion) in [
    (const Size(390, 844), 1.0, Brightness.dark, false),
    (const Size(320, 740), 1.6, Brightness.dark, false),
    (const Size(320, 740), 2.0, Brightness.dark, false),
    (const Size(320, 568), 2.0, Brightness.light, false),
    (const Size(390, 844), 1.0, Brightness.light, true),
  ]) {
    testWidgets(
      'vault request route, immutable review and rendered hidden ACK at $size/$scale/$brightness reducedMotion=$reducedMotion',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reducedMotion);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final service = RecordingReviewScanService();
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        );
        final signer = SealController(
          CustodyObservationNative(),
          fixtureLoader: () async =>
              throw StateError('The real route must not load a fixture'),
        );
        addTearDown(signer.dispose);
        addTearDown(service.privacy.close);
        CameraResult? cameraResult;
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: SealApp(
              controller: signer,
              vaultService: vault,
              accountService: RecordingAccountService(),
              reviewScanService: service,
              requestCameraService: RequestCamera(),
              cameraBuilder: (handle, result) {
                cameraResult = result;
                return const ColoredBox(
                  key: ValueKey('request-camera'),
                  color: Colors.black,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(vault.inspections, 1);
        await tester.scrollUntilVisible(find.text('Scan request'), 180);
        await Scrollable.ensureVisible(
          tester.element(find.text('Scan request')),
          alignment: .3,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Scan request'));
        await tester.pumpAndSettle();
        expect(find.text('Review before you sign'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Start scan').hitTestable(),
          180,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Start scan'));
        await tester.pumpAndSettle();
        final camera = find.byKey(const ValueKey('request-camera'));
        if (size == const Size(320, 568) && scale == 2) {
          // The compact camera-first layout must expose the complete preview
          // before any scrolling, while keeping cancellation available.
          final cameraRect = tester.getRect(camera);
          expect(cameraRect.left, greaterThanOrEqualTo(0));
          expect(cameraRect.top, greaterThanOrEqualTo(0));
          expect(cameraRect.right, lessThanOrEqualTo(size.width));
          expect(cameraRect.bottom, lessThanOrEqualTo(size.height));
          expect(cameraRect.height, greaterThan(0));
          expect(camera.hitTestable(), findsOneWidget);
          final cancel = find.byKey(const ValueKey('request-cancel-scan-dock'));
          expect(find.text('Cancel scan').hitTestable(), findsOneWidget);
          expect(
            cameraRect.bottom,
            lessThanOrEqualTo(tester.getRect(cancel).top),
          );
          final dockRect = tester.getRect(cancel);
          await captureDesignSurface(
            tester,
            boundaryKey: key,
            scenario: 'ordinary-scan-initial',
            viewport: (
              name: '320-short-200-light',
              size: size,
              textScale: scale,
              brightness: brightness,
            ),
            primaryControls: ['Cancel scan'],
            evidence: {
              'initialViewport': true,
              'scrollPerformedBeforeCapture': false,
              'cameraRect': {
                'left': cameraRect.left,
                'top': cameraRect.top,
                'right': cameraRect.right,
                'bottom': cameraRect.bottom,
              },
              'cancelDockRect': {
                'top': dockRect.top,
                'bottom': dockRect.bottom,
              },
              'cameraInput': 'test-only solid preview; no sensor execution',
            },
          );
        } else {
          await tester.scrollUntilVisible(camera, 120);
        }
        expect(camera, findsOneWidget);
        expect(service.starts, hasLength(1));
        final id = service.starts.single;
        final handle = RecordingReviewScanService.session(id, 1).handle;
        final nativeReview = requestReviewFixture(handle);
        final reviewFields = nativeReview['review'] as Map<String, dynamic>;
        cameraResult!(nativeReview);
        await tester.pumpAndSettle();
        expect(find.text('Review payment'), findsOneWidget);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(vault.inspections, 1);
        final recipientSummary = tester.widget<Semantics>(
          find.byKey(const ValueKey('value-flow-recipient-summary-0')),
        );
        expect(
          recipientSummary.properties.label,
          'To recipient, 0.00200000 ZEC',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('value-flow-recipient-number-0')),
              )
              .textSpan!
              .toPlainText(),
          '0.00200000',
        );
        expect(
          find.text('From Account\u00A00', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('Selected input', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('Input pool · Ironwood', skipOffstage: false),
          findsOneWidget,
        );
        expect(find.text('To recipient', skipOffstage: false), findsOneWidget);
        expect(
          find.text('Recipient output · Ironwood', skipOffstage: false),
          findsOneWidget,
        );
        expect(find.text('Network fee', skipOffstage: false), findsOneWidget);
        expect(
          find.text('Change retained', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('Change output · Ironwood', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('Seal G1 synthetic external memo', skipOffstage: false),
          findsNothing,
        );
        expect(find.text('Recipient total', skipOffstage: false), findsNothing);
        expect(find.text('Payment total', skipOffstage: false), findsNothing);
        expect(find.byKey(const ValueKey('review-more')), findsNothing);
        expect(find.text('More below'), findsNothing);
        expect(find.text('End of payment details'), findsNothing);
        expect(find.text('Discard request'), findsNothing);
        expect(
          find.text('Includes 0.00010000 ZEC network fee', skipOffstage: false),
          scale == 1.0 ? findsOneWidget : findsNothing,
        );
        expect(find.text('Hold to sign').hitTestable(), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey('ordinary-review-decision-dock'),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        final reviewScroll = Scrollable.of(
          tester.element(
            find.byKey(
              const ValueKey('value-flow-source'),
              skipOffstage: false,
            ),
          ),
        ).position;
        expect(
          find.byKey(const ValueKey('scroll-bottom-fade')),
          findsOneWidget,
        );
        reviewScroll.jumpTo(reviewScroll.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('scroll-bottom-fade')), findsNothing);
        reviewScroll.jumpTo(0);
        await tester.pumpAndSettle();
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final pixels = await boundary.toImage();
          final bytes = await pixels.toByteData(format: ui.ImageByteFormat.png);
          final destination = File(
            '../artifacts/flutter-captures/request-review-${size.width.toInt()}-$scale-${brightness.name}.png',
          );
          await destination.parent.create(recursive: true);
          await destination.writeAsBytes(bytes!.buffer.asUint8List());
          pixels.dispose();
        });
        expect(service.approvals, isEmpty);
        expect(service.cancellations, isEmpty);
        expect(service.acknowledgements, isEmpty);
        final address = _chunked(
          (reviewFields['external'] as Map<String, dynamic>)['address']
              as String,
        );
        await tester.scrollUntilVisible(address, 200);
        expect(address, findsOneWidget);
        final memo = find.byKey(const ValueKey('value-flow-recipient-memo-0'));
        await Scrollable.ensureVisible(
          tester.element(memo),
          alignment: 0.5,
          duration: Duration.zero,
        );
        await tester.pump();
        await tester.tap(
          find.descendant(of: memo, matching: find.text('Memo')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Seal G1 synthetic external memo', skipOffstage: false),
          findsOneWidget,
        );
        final changeAddress = _chunked(
          (reviewFields['change'] as Map<String, dynamic>)['address'] as String,
        );
        await tester.scrollUntilVisible(changeAddress, 200);
        expect(changeAddress, findsOneWidget);
        service.onAcknowledge = (_) async {
          expect(
            find.byKey(const ValueKey('transaction-value-flow')),
            findsNothing,
          );
          expect(find.byKey(const ValueKey('request-camera')), findsNothing);
          expect(find.text('Closing private request'), findsOneWidget);
        };
        await tester.tap(find.byTooltip('Close request'));
        expect(service.acknowledgements, isEmpty);
        await tester.pumpAndSettle();
        expect(service.cancellations, [id]);
        expect(service.acknowledgements, [id]);
        await tester.scrollUntilVisible(find.text('Scan request'), 180);
        expect(find.text('Scan request'), findsOneWidget);
        expect(vault.inspections, 1);
        expect(vault.authenticatedInspections, 1);
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Scan request'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Scan request'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Start scan').hitTestable(),
          180,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Start scan'));
        await tester.pumpAndSettle();
        final signedId = service.starts.last;
        final signedHandle = RecordingReviewScanService.session(
          signedId,
          2,
        ).handle;
        cameraResult!(requestReviewFixture(signedHandle));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Total leaving Account\u00A00'),
          220,
        );
        expect(find.text('Total leaving Account\u00A00'), findsOneWidget);
        expect(find.text('Discard request'), findsNothing);
        await tester.ensureVisible(find.text('Hold to sign'));
        await tester.pumpAndSettle();
        late void Function() finishApproval;
        service.onApprove = (id, review) {
          final pending = Completer<SigningResponseDisplay>();
          finishApproval = () =>
              pending.complete(responseDisplayFixture(id, review));
          return pending.future;
        };
        await tester.tap(find.text('Hold to sign'));
        await tester.pump();
        expect(service.approvals, isEmpty);
        final approvalGesture = await tester.startGesture(
          tester.getCenter(find.byType(HoldToApprove)),
        );
        await tester.pump(const Duration(milliseconds: 1199));
        expect(service.approvals, isEmpty);
        expect(find.text('Release to cancel'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1));
        await approvalGesture.up();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('authorizing-approval-summary')),
          findsOneWidget,
        );
        expect(find.text('Authenticate to sign'), findsOneWidget);
        expect(find.text('Single payment · 1 transaction'), findsOneWidget);
        expect(
          find.text('Includes 0.00010000 ZEC network fee'),
          findsOneWidget,
        );
        finishApproval();
        await tester.pumpAndSettle();
        service.onApprove = null;
        expect(service.approvals, [signedId]);
        expect(find.text('Signed response'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsOneWidget);
        final qrPlate = find.descendant(
          of: find.byType(QrFramePlayer),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          ),
        );
        final qrRect = tester.getRect(qrPlate);
        final qrViewport = tester.getRect(
          find.ancestor(of: qrPlate, matching: find.byType(Scrollable)).first,
        );
        expect(qrRect.width, qrRect.height);
        expect(qrRect.top, greaterThanOrEqualTo(qrViewport.top));
        expect(qrRect.bottom, lessThanOrEqualTo(qrViewport.bottom));
        final responseInstruction = find.text(
          'Scan it with your wallet app. Keep this screen open until the app has received every part.',
        );
        if (responseInstruction.evaluate().isNotEmpty) {
          expect(
            tester.getTopLeft(qrPlate).dy,
            lessThan(tester.getTopLeft(responseInstruction).dy),
          );
        } else {
          await tester.scrollUntilVisible(responseInstruction, 180);
          await tester.ensureVisible(responseInstruction);
          await tester.pumpAndSettle();
          expect(responseInstruction.hitTestable(), findsOneWidget);
        }
        expect(
          scale == 1.0
              ? find.text('My wallet scanned it').hitTestable()
              : find.text('My wallet scanned it', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('ordinary-response-decision-dock'),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        await Scrollable.ensureVisible(
          tester.element(find.byType(QrFramePlayer, skipOffstage: false)),
          alignment: .3,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '../artifacts/flutter-captures/signed-response-${size.width.toInt()}-$scale-${brightness.name}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        service.onAcknowledge = (_) async {
          expect(find.byType(QrFramePlayer), findsNothing);
        };
        await tester.scrollUntilVisible(find.text('My wallet scanned it'), 220);
        await tester.ensureVisible(find.text('My wallet scanned it'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('My wallet scanned it'));
        await tester.pumpAndSettle();
        expect(service.cancellations, [id, signedId]);
        expect(service.acknowledgements, [id, signedId]);
        expect(find.text('Signed locally'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsNothing);
        expect(find.byType(HazeSeal), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_outline), findsNothing);
        final signedHeading = tester.widget<Text>(find.text('Signed locally'));
        expect(signedHeading.style?.fontFamily, HazeType.status.fontFamily);
        expect(signedHeading.style?.fontSize, HazeType.status.fontSize);
        expect(
          signedHeading.style?.color,
          Theme.of(tester.element(find.text('Signed locally')))
              .colorScheme
              .onSurface,
        );
        expect(
          tester.getTopLeft(find.byType(HazeSeal)).dx,
          closeTo(tester.getTopLeft(find.text('Signed locally')).dx, 0.5),
        );
        expect(
          tester.getTopLeft(find.byType(HazeSeal)).dy,
          lessThan(tester.getTopLeft(find.text('Signed locally')).dy),
        );
        expect(
          tester.getSemantics(find.text('Signed locally')),
          isSemantics(label: 'Signed locally', isHeader: true),
        );
        await tester.ensureVisible(find.text('Back to home'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Back to home'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Scan request'), 180);
        expect(find.text('Scan request'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }

  testWidgets('announces private request phases and returned status', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final (controller, service) = await _pumpRequestScreen(tester);
    final pendingStart = Completer<ReviewScanSession>();
    service.onStart = (_) => pendingStart.future;
    expect(
      find.byKey(const ValueKey('request-profile-choice')),
      findsOneWidget,
    );

    SemanticsNode phaseNode(RequestPhase phase) => tester.getSemantics(
      find.byKey(ValueKey('request-phase-${phase.name}')),
    );

    final starting = controller.start();
    await tester.pump();
    await tester.pump();
    expect(controller.phase, RequestPhase.authenticating);
    expect(
      phaseNode(RequestPhase.authenticating),
      isSemantics(
        label: 'Authentication requested. Confirm the system prompt to open the request.',
        isLiveRegion: true,
      ),
    );

    final id = controller.operationId!;
    final session = RecordingReviewScanService.session(id, 1);
    pendingStart.complete(session);
    await starting;
    await tester.pump();
    controller.acceptCameraResult(
      id,
      session.handle,
      requestReviewFixture(session.handle),
    );
    await tester.pump();
    expect(
      phaseNode(RequestPhase.reviewing),
      isSemantics(
        label: 'Request ready for review. Check the payment details before signing.',
        isLiveRegion: true,
      ),
    );
    expect(find.bySemanticsLabel('Review payment'), findsOneWidget);

    final pendingApproval = Completer<SigningResponseDisplay>();
    service.onApprove = (_, _) => pendingApproval.future;
    final approving = controller.approve();
    await tester.pump();
    expect(
      phaseNode(RequestPhase.authorizing),
      isSemantics(
        label: 'Signing authentication requested. Confirm the system prompt to sign.',
        isLiveRegion: true,
      ),
    );

    pendingApproval.complete(responseDisplayFixture(id, controller.review!));
    await approving;
    await tester.pump();
    expect(
      phaseNode(RequestPhase.responded),
      isSemantics(
        label: 'Signed response ready. Scan it with your wallet app.',
        isLiveRegion: true,
      ),
    );
    expect(find.bySemanticsLabel('Signed response'), findsOneWidget);

    await controller.acknowledgeResponse();
    await tester.pump();
    expect(
      phaseNode(RequestPhase.handoff),
      isSemantics(
        label: 'Signed response handoff confirmed.',
        isLiveRegion: true,
      ),
    );

    await controller.close(
      message: 'Request closed. Start a new scan when you are ready.',
    );
    await tester.pump();
    final returnedStatus = find.byType(HazeStatusBlock);
    expect(returnedStatus, findsOneWidget);
    expect(
      tester.getSemantics(returnedStatus),
      isSemantics(isLiveRegion: true),
    );
    expect(find.byKey(const ValueKey('request-phase-idle')), findsNothing);

    service.onStart = null;
    await controller.start();
    await tester.pump();
    final mismatchedId = controller.operationId!;
    final mismatchedHandle = controller.scanHandle!;
    controller.acceptCameraResult(mismatchedId, mismatchedHandle, {
      'ok': false,
      'handle': mismatchedHandle,
      'error': 'wrong_network',
    });
    await tester.pumpAndSettle();
    expect(find.text('Different network'), findsOneWidget);
    expect(
      find.text(
        'Check the network in your wallet app, then scan a matching request.',
      ),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(find.byType(HazeStatusBlock)),
      isSemantics(isLiveRegion: true),
    );

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    semantics.dispose();
  });

  testWidgets(
    'scan names its direction, caps progress below full and docks Cancel scan',
    (tester) async {
      final (controller, service) = await _pumpRequestScreen(tester);
      await controller.start();
      await tester.pump();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;

      final direction = find.byType(HazeDirectionLabel);
      expect(direction, findsOneWidget);
      expect(
        tester.widget<HazeDirectionLabel>(direction).direction,
        HazeDirection.fromWalletApp,
      );
      expect(find.bySemanticsLabel('From your wallet app'), findsOneWidget);
      final heading = find.text('Scan the request shown in your wallet app');
      expect(
        tester.widget<Text>(heading).style,
        Theme.of(tester.element(heading)).textTheme.titleLarge,
      );
      expect(
        tester.getRect(direction).bottom,
        lessThanOrEqualTo(tester.getRect(heading).top),
      );
      expect(
        tester.getRect(direction).left,
        closeTo(tester.getRect(heading).left, 0.5),
      );

      expect(find.text('Receiving request…'), findsOneWidget);
      // Focus exposes exact counts, while live speech changes only at bounded
      // milestones instead of once per camera frame.
      SemanticsNode progressNode() => tester.getSemantics(
        find.byKey(const ValueKey('request-scan-progress')),
      );
      SemanticsNode announcementNode() => tester.getSemantics(
        find.byKey(const ValueKey('request-scan-progress-announcement')),
      );
      expect(progressNode().label, 'Waiting for QR frames…\nReceiving request');
      expect(progressNode().value, '0%');
      expect(
        announcementNode(),
        isSemantics(label: 'Waiting for QR frames.', isLiveRegion: true),
      );
      HazeProgressBar bar() =>
          tester.widget<HazeProgressBar>(find.byType(HazeProgressBar));
      expect(bar().label, 'Receiving request');
      expect(bar().value, 0);
      expect(
        tester.getRect(find.byType(HazeProgressBar)).top,
        greaterThan(tester.getRect(find.text('Receiving request…')).bottom),
      );

      Future<void> progress(int unique, int expected) async {
        controller.acceptCameraResult(id, handle, {
          'ok': true,
          'handle': handle,
          'status': 'incomplete',
          'uniqueFragments': unique,
          'expectedFragments': expected,
        });
        await tester.pump();
      }

      await progress(1, 100);
      expect(
        announcementNode(),
        isSemantics(label: 'Receiving request started.', isLiveRegion: true),
      );
      await progress(2, 100);
      expect(announcementNode().label, 'Receiving request started.');
      await progress(25, 100);
      expect(announcementNode().label, 'Request scan progress, 25 percent.');
      await progress(50, 100);
      expect(bar().value, 0.5);
      expect(
        progressNode().label,
        '50 unique frames · 100 source parts\nReceiving request',
      );
      expect(progressNode().value, '50%');
      expect(announcementNode().label, 'Request scan progress, 50 percent.');

      await progress(75, 100);
      expect(announcementNode().label, 'Request scan progress, 75 percent.');

      // Every source part counted, but the request is not complete yet.
      await progress(100, 100);
      expect(controller.phase, RequestPhase.scanning);
      expect(controller.scanHandle, handle);
      expect(bar().value, 0.95);
      expect(progressNode().value, '95%');
      expect(
        progressNode().label,
        '100 unique frames · 100 source parts\nReceiving request',
      );
      expect(announcementNode().label, 'Request scan progress, 95 percent.');
      await progress(101, 100);
      expect(bar().value, 0.95);
      expect(progressNode().value, '95%');
      expect(
        progressNode().label,
        '101 unique frames · 100 source parts\nReceiving request',
      );
      expect(announcementNode().label, 'Request scan progress, 95 percent.');

      final cancel = find.text('Cancel scan');
      expect(cancel, findsOneWidget);
      expect(
        find.ancestor(
          of: cancel,
          matching: find.byKey(const ValueKey('request-cancel-scan-dock')),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(of: cancel, matching: find.byType(HazeActionDock)),
        findsOneWidget,
      );
      expect(
        find.ancestor(of: cancel, matching: find.byType(Scrollable)),
        findsNothing,
      );
      expect(cancel.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(controller.scanHandle, isNull);
      expect(controller.hasOwner, isFalse);
      expect(service.cancellations, [id]);
      expect(find.text('Cancel scan'), findsNothing);
      expect(find.text('Start scan'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets('signed response names its direction under the QR at $scale', (
      tester,
    ) async {
      final (controller, _) = await _pumpRequestScreen(
        tester,
        textScale: scale,
      );
      await controller.start();
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(
        controller.operationId!,
        handle,
        requestReviewFixture(handle),
      );
      await controller.approve();
      await tester.pumpAndSettle();
      expect(controller.response, isNotNull);

      final direction = find.byType(HazeDirectionLabel);
      expect(direction, findsOneWidget);
      expect(
        tester.widget<HazeDirectionLabel>(direction).direction,
        HazeDirection.toWalletApp,
      );
      expect(find.bySemanticsLabel('To your wallet app'), findsOneWidget);
      final qrPlate = find.descendant(
        of: find.byType(QrFramePlayer),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is QrMatrixPainter,
        ),
      );
      final heading = find.text(
        'Return this to your wallet app',
        skipOffstage: false,
      );
      final label = tester.getRect(direction);
      expect(label.top, greaterThanOrEqualTo(tester.getRect(qrPlate).bottom));
      expect(label.bottom, lessThanOrEqualTo(tester.getRect(heading).top));
      expect(
        tester.getRect(find.byType(QrFramePlayer)).overlaps(label),
        isFalse,
      );
      expect(tester.getRect(qrPlate).width, tester.getRect(qrPlate).height);

      // Large text keeps the acknowledgement alone in the dock.
      final acknowledge = find.text('My wallet scanned it');
      final discard = find.text('Discard response', skipOffstage: false);
      expect(
        find.ancestor(of: acknowledge, matching: find.byType(HazeActionDock)),
        scale == 2.0 ? findsOneWidget : findsNothing,
      );
      expect(
        find.ancestor(of: discard, matching: find.byType(Scrollable)),
        scale == 2.0 ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });
  }

  for (final action in ['Discard response', 'Hide signed response']) {
    testWidgets(
      '$action hides a signed response and shows ambiguity before another scan',
      (tester) async {
        final (controller, service) = await _pumpRequestScreen(
          tester,
          closeControllerOnExit: true,
        );
        await controller.start();
        final id = controller.operationId!;
        final handle = controller.scanHandle!;
        controller.acceptCameraResult(id, handle, requestReviewFixture(handle));
        await controller.approve();
        await tester.pumpAndSettle();
        expect(find.byType(QrFramePlayer), findsOneWidget);

        if (action == 'Hide signed response') {
          await tester.tap(find.byTooltip(action));
        } else {
          await tester.tap(find.text(action));
        }
        await tester.pumpAndSettle();

        expect(find.byType(QrFramePlayer), findsNothing);
        expect(find.text('Signed response hidden'), findsOneWidget);
        expect(
          find.text(
            'It may already be in your wallet app. Check before signing again.',
          ),
          findsOneWidget,
        );
        expect(find.text('Start scan'), findsOneWidget);
        expect(service.cancellations, [id]);
        expect(service.acknowledgements, [id]);
        expect(controller.hasUnconfirmedResponse, isTrue);

        // AppController may close the route again while returning Home. The
        // public marker survives, and reopening the request route restores the
        // warning without retaining review or QR data.
        await controller.close();
        await tester.pumpAndSettle();
        expect(controller.message, isNull);
        expect(controller.hasUnconfirmedResponse, isTrue);
        expect(find.text('Signed response hidden'), findsOneWidget);
        expect(service.cancellations, [id]);
        expect(service.acknowledgements, [id]);

        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RequestScreen(
              controller: controller,
              onExit: controller.close,
              cameraBuilder: (_, _) => const ColoredBox(
                key: ValueKey('request-camera'),
                color: Colors.black,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Signed response hidden'), findsOneWidget);
        expect(find.text('Start scan'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
      },
    );
  }
}

Future<(RequestController, RecordingReviewScanService)> _pumpRequestScreen(
  WidgetTester tester, {
  double textScale = 1,
  bool closeControllerOnExit = false,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final service = RecordingReviewScanService();
  addTearDown(service.privacy.close);
  final controller = RequestController(
    service,
    camera: RequestCamera(),
    waitForHiddenFrame: Future<void>.value,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: RequestScreen(
        controller: controller,
        onExit: closeControllerOnExit ? controller.close : Future<void>.value,
        cameraBuilder: (_, _) => const ColoredBox(
          key: ValueKey('request-camera'),
          color: Colors.black,
        ),
      ),
    ),
  );
  return (controller, service);
}

Finder _chunked(String value) => find.byWidgetPredicate(
  (widget) => widget is HazeChunkedValue && widget.value == value,
);
