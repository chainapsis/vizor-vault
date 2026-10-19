import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/lazy_qr_frame_player.dart';
import 'package:seal/ui/qr_camera.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/request_screen.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/shared_request_controller.dart';

import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

const _sharedChannel = MethodChannel('com.chainapsis.seal/native');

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
      'production route auto-starts and completes shared signing at $size/$scale/$brightness reducedMotion=$reducedMotion',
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

        final channelCalls = <MethodCall>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(_sharedChannel, (call) async {
          channelCalls.add(call);
          final arguments = Map<String, dynamic>.from(call.arguments as Map);
          final id = arguments['id'] as String;
          return switch (call.method) {
            'startSigningScan' => {
              'version': 1,
              'id': id,
              'handle': sharedSpendFixtureHandle,
              'phase': 'scanning',
              'remainingMs': 120000,
            },
            'acknowledgeSigningScanHidden' => {
              'version': 1,
              'id': id,
              'phase': 'reviewing',
            },
            'finishSharedSpend' => {
              'version': 1,
              'id': id,
              'phase': 'response',
              'displayId': sharedSpendFixtureDisplayId,
              'frameCount': 1,
              'remainingMs': 120000,
            },
            'sharedSpendResponseFrame' => {
              'version': 1,
              'id': id,
              'displayId': sharedSpendFixtureDisplayId,
              'index': arguments['index'],
              'count': 1,
              'size': 21,
              'modules': '1${'0' * 440}',
            },
            'beginQrPresentation' => {
              'version': 1,
              'id': id,
              'status': 'active',
            },
            'endQrPresentation' => {'version': 1, 'id': id, 'status': 'ended'},
            'cancelSigningScan' => {
              'version': 1,
              'id': id,
              'status': 'revoked',
            },
            'concealSharedSpendResponse' => {
              'version': 1,
              'id': id,
              'status': 'hidden',
            },
            'acknowledgeSharedSpendHidden' => {
              'version': 1,
              'id': id,
              'status': 'closed',
            },
            _ => throw StateError(
              'Unexpected shared route call ${call.method}',
            ),
          };
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(_sharedChannel, null),
        );

        final service = RecordingSharedSpendService();
        addTearDown(service.dispose);
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        );
        final signer = SealController(
          CustodyObservationNative(),
          fixtureLoader: () async =>
              throw StateError('The production route must not load a fixture'),
        );
        addTearDown(signer.dispose);
        CameraResult? cameraResult;
        await tester.pumpWidget(
          SealApp(
            passphraseService: PassphraseFake(),
            controller: signer,
            vaultService: vault,
            accountService: RecordingAccountService(),
            sharedSpendService: service,
            requestCameraService: RequestCamera(),
            cameraBuilder: (handle, result) {
              expect(handle, sharedSpendFixtureHandle);
              cameraResult = result;
              return const ColoredBox(
                key: ValueKey('request-camera'),
                color: Colors.black,
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        expect(vault.inspections, 1);
        await tester.ensureVisible(find.text('Scan request'));
        await _pumpSharedRoute(tester);
        await tester.tap(find.text('Scan request').hitTestable());
        await _pumpSharedRoute(tester);

        expect(service.starts, hasLength(1));
        final firstId = service.starts.single;
        expect(find.text('Step 1 of 2'), findsNothing);
        expect(
          find.byKey(const ValueKey('request-camera'), skipOffstage: false),
          findsOneWidget,
        );
        expect(find.text('Start scan'), findsNothing);
        expect(find.byTooltip('Close request').hitTestable(), findsOneWidget);

        cameraResult!({'ok': true, 'review': 'untrusted preview result'});
        await _pumpSharedRoute(tester);
        expect(find.text('Step 1 of 2'), findsNothing);
        expect(service.approvals, isEmpty);

        service.emitProgress(firstId, uniqueFragments: 4, expectedFragments: 4);
        await _pumpSharedRoute(tester);
        expect(
          find.text('Receiving request… 95% estimated', skipOffstage: false),
          findsOneWidget,
        );
        expect(find.text('Review send'), findsNothing);

        service.emitScanReady(firstId);
        await _pumpSharedRoute(tester);
        expect(
          find.byKey(const ValueKey('request-camera'), skipOffstage: false),
          findsNothing,
        );
        expect(service.roundScanAcknowledgements, [firstId]);
        service.emitReview(firstId);
        await _pumpSharedRoute(tester);

        expect(find.text('Review payment'), findsOneWidget);
        expect(find.text('Slide to sign'), findsWidgets);
        final frozenBinding = service.approvalBindings.length;
        final semantics = tester.ensureSemantics();
        tester.semantics.tap(find.semantics.byLabel('Slide to sign'));
        semantics.dispose();
        await _pumpSharedRoute(tester);

        expect(service.approvals, [firstId]);
        expect(service.approvalBindings, hasLength(frozenBinding + 1));
        expect(find.text('Show to your wallet app'), findsOneWidget);
        expect(find.text('My wallet scanned it'), findsOneWidget);
        expect(find.byType(LazyQrFramePlayer), findsOneWidget);
        expect(
          channelCalls.where((call) => call.method == 'beginQrPresentation'),
          hasLength(1),
        );

        await tester.tap(find.text('My wallet scanned it'));
        await _pumpSharedRoute(tester);
        expect(find.text('Sign a payment'), findsOneWidget);
        expect(
          find.text(SharedRequestController.unconfirmedResponseMessage),
          findsOneWidget,
        );
        expect(service.cancellations, isEmpty);
        expect(service.acknowledgements, isEmpty);
        expect(service.concealedResponses, [
          (id: firstId, displayId: sharedSpendFixtureDisplayId),
        ]);
        expect(
          channelCalls.where((call) => call.method == 'endQrPresentation'),
          hasLength(1),
        );

        await tester.ensureVisible(find.text('Scan request'));
        await _pumpSharedRoute(tester);
        await tester.tap(find.text('Scan request').hitTestable());
        await _pumpSharedRoute(tester);
        expect(service.starts, hasLength(2));
        expect(find.text('Step 1 of 2'), findsNothing);
        expect(find.text('Start scan'), findsNothing);
        expect(
          find.text(SharedRequestController.unconfirmedResponseMessage),
          findsNothing,
        );
        await tester.tap(find.byTooltip('Close request'));
        await _pumpSharedRoute(tester);
        expect(find.text('Sign a payment'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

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
      // Speech keeps the exact frame counts with the bar's label and value.
      SemanticsNode progressNode() => tester.getSemantics(
        find.byKey(const ValueKey('request-scan-progress')),
      );
      expect(progressNode().label, 'Waiting for QR frames…\nReceiving request');
      expect(progressNode().value, '0%');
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

      await progress(2, 4);
      expect(bar().value, 0.5);
      expect(
        progressNode().label,
        '2 unique frames · 4 source parts\nReceiving request',
      );
      expect(progressNode().value, '50%');

      // Every source part counted, but the request is not complete yet.
      await progress(4, 4);
      expect(controller.phase, RequestPhase.scanning);
      expect(controller.scanHandle, handle);
      expect(bar().value, 0.95);
      expect(progressNode().value, '95%');
      expect(
        progressNode().label,
        '4 unique frames · 4 source parts\nReceiving request',
      );
      await progress(6, 4);
      expect(bar().value, 0.95);
      expect(progressNode().value, '95%');
      expect(
        progressNode().label,
        '6 unique frames · 4 source parts\nReceiving request',
      );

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
}

Future<void> _pumpSharedRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

Future<(RequestController, RecordingReviewScanService)> _pumpRequestScreen(
  WidgetTester tester, {
  double textScale = 1,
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
        onExit: Future<void>.value,
        cameraBuilder: (_, _) => const ColoredBox(
          key: ValueKey('request-camera'),
          color: Colors.black,
        ),
      ),
    ),
  );
  return (controller, service);
}
