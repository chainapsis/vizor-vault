import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/qr_camera.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final (name, path) in [
      ('Geist', 'assets/fonts/Geist-Regular.ttf'),
      ('Geist Mono', 'assets/fonts/GeistMono-Regular.ttf'),
      ('Young Serif', 'assets/fonts/YoungSerif-Regular.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
    ]) {
      await (FontLoader(name)..addFont(rootBundle.load(path))).load();
    }
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final (size, scale, brightness) in [
    (const Size(390, 844), 1.0, Brightness.dark),
    (const Size(320, 740), 1.6, Brightness.dark),
    (const Size(320, 740), 2.0, Brightness.dark),
    (const Size(390, 844), 1.0, Brightness.light),
  ]) {
    testWidgets(
      'vault request route, immutable review and rendered hidden ACK at $size/$scale/$brightness',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
        await tester.scrollUntilVisible(find.text('Scan signing request'), 180);
        await Scrollable.ensureVisible(
          tester.element(find.text('Scan signing request')),
          alignment: .3,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Scan signing request'));
        await tester.pumpAndSettle();
        expect(find.text('Review before you sign'), findsOneWidget);
        await tester.ensureVisible(find.text('Start scan'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Start scan'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('request-camera')), findsOneWidget);
        expect(service.starts, hasLength(1));
        final id = service.starts.single;
        final handle = RecordingReviewScanService.session(id, 1).handle;
        cameraResult!(requestReviewFixture(handle));
        await tester.pumpAndSettle();
        expect(find.text('Review payment'), findsOneWidget);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(vault.inspections, 1);
        expect(find.text('0.00200000 ZEC'), findsNWidgets(2));
        expect(
          find.text(
            requestReviewFixture(handle)['review']['external']['address'],
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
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
        service.onAcknowledge = (_) async {
          expect(find.byKey(const ValueKey('payment-amount')), findsNothing);
          expect(find.byKey(const ValueKey('request-camera')), findsNothing);
          expect(find.text('Closing private request'), findsOneWidget);
        };
        await tester.scrollUntilVisible(find.text('Discard request'), 300);
        await tester.tap(find.text('Discard request'));
        expect(service.acknowledgements, isEmpty);
        await tester.pumpAndSettle();
        expect(service.cancellations, [id]);
        expect(service.acknowledgements, [id]);
        expect(find.text('Start scan'), findsOneWidget);
        expect(vault.inspections, 1);
        await tester.tap(find.byTooltip('Close request'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Scan signing request'), 180);
        expect(find.text('Scan signing request'), findsOneWidget);
        expect(vault.inspections, 2);
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Scan signing request'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Scan signing request'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Start scan'));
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
        await tester.scrollUntilVisible(find.text('Approve and sign'), 220);
        expect(find.text('Total leaving Account 0'), findsOneWidget);
        await tester.ensureVisible(find.text('Approve and sign'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Approve and sign'));
        await tester.pumpAndSettle();
        expect(service.approvals, [signedId]);
        expect(find.text('Signed response'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsOneWidget);
        await Scrollable.ensureVisible(
          tester.element(find.byType(QrFramePlayer)),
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
        await tester.scrollUntilVisible(find.text('Vizor scanned it'), 220);
        await tester.ensureVisible(find.text('Vizor scanned it'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Vizor scanned it'));
        await tester.pumpAndSettle();
        expect(service.cancellations, [id, signedId]);
        expect(service.acknowledgements, [id, signedId]);
        expect(find.text('Signed locally'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsNothing);
        await tester.ensureVisible(find.text('Back to home'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Back to home'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Scan signing request'), 180);
        expect(find.text('Scan signing request'), findsOneWidget);
        expect(find.byType(QrFramePlayer), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }
}
