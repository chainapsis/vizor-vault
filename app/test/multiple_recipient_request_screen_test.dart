import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/review.dart';
import 'package:seal/data/review_scan_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/qr_camera.dart';
import 'package:seal/ui/hold_to_approve.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/multiple_recipient_fakes.dart';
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
    (const Size(390, 844), 1.0, Brightness.light),
    (const Size(320, 740), 2.0, Brightness.dark),
  ]) {
    testWidgets(
      'renders bounded multiple-recipient review at $size/$scale/$brightness',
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
        final signer = SealController(
          CustodyObservationNative(),
          fixtureLoader: () async =>
              throw StateError('The real route must not load a fixture'),
        );
        addTearDown(signer.dispose);
        addTearDown(service.privacy.close);
        CameraResult? cameraResult;
        final captureKey = GlobalKey();

        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: SealApp(
              controller: signer,
              vaultService: MemoryVaultService(
                state: VaultState.locked,
                profile: RecoveryProfile.androidStrongBox.wireId,
              ),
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
        await tester.scrollUntilVisible(
          find.text('Scan request').hitTestable(),
          180,
        );
        await tester.tap(find.text('Scan request'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Multiple recipients').hitTestable(),
          180,
        );
        await tester.tap(find.text('Multiple recipients'));
        await tester.pump();
        await tester.scrollUntilVisible(
          find.text('Start scan').hitTestable(),
          180,
        );
        await tester.tap(find.text('Start scan'));
        await tester.pumpAndSettle();

        final id = service.starts.single;
        expect(service.startProfiles, [ReviewScanProfile.multipleRecipientV1]);
        final handle = RecordingReviewScanService.session(
          id,
          1,
          profile: ReviewScanProfile.multipleRecipientV1,
        ).handle;
        final nativeReview = multipleRecipientReview(handle: handle);
        cameraResult!(nativeReview);
        await tester.pumpAndSettle();

        expect(find.text('Review recipients'), findsOneWidget);
        expect(find.text('One transaction · 3 recipients'), findsOneWidget);
        expect(find.text('0.00600000 ZEC'), findsNWidgets(2));
        expect(find.text('Recipient outputs'), findsNothing);
        expect(find.text('Shielded · Ironwood'), findsOneWidget);
        expect(find.byKey(const ValueKey('review-more')), findsNothing);
        expect(
          find.byKey(const ValueKey('scroll-bottom-fade')),
          findsOneWidget,
        );
        expect(find.text('More below'), findsNothing);
        expect(service.approvals, isEmpty);
        expect(service.cancellations, isEmpty);
        expect(service.acknowledgements, isEmpty);
        expect(tester.takeException(), isNull);

        final reviewScroll = Scrollable.of(
          tester.element(
            find.byKey(
              const ValueKey('multiple-recipient-total'),
              skipOffstage: false,
            ),
          ),
        ).position;
        reviewScroll.jumpTo(0);
        await tester.pump();
        await _capture(
          tester,
          captureKey,
          'multiple-recipient-review-${size.width.toInt()}-$scale-${brightness.name}.png',
        );

        await tester.tap(find.text('Shielded · Ironwood'));
        await tester.pumpAndSettle();
        expect(find.text('Recipient outputs'), findsOneWidget);
        expect(find.text('Ironwood'), findsNWidgets(3));
        await tester.tap(find.text('Shielded · Ironwood'));
        await tester.pumpAndSettle();

        final semantics = tester.ensureSemantics();
        try {
          await tester.scrollUntilVisible(find.text('Fees and change'), 220);
          await tester.pumpAndSettle();
          final feesHeading = find.bySemanticsLabel(
            RegExp(r'^Fees and change$'),
          );
          expect(feesHeading, findsOneWidget);
          final feesHeadingData = tester
              .getSemantics(feesHeading)
              .getSemanticsData();
          expect(feesHeadingData.label, 'Fees and change');
          expect(feesHeadingData.flagsCollection.isHeader, isTrue);
          final feesSection = find
              .ancestor(
                of: find.text('Fees and change'),
                matching: find.byType(Column),
              )
              .first;
          expect(
            find.descendant(
              of: feesSection,
              matching: find.text('0.00625000 ZEC'),
            ),
            findsOneWidget,
          );
          expect(service.approvals, isEmpty);
        } finally {
          semantics.dispose();
        }

        await tester.scrollUntilVisible(
          find.byType(HoldToApprove).hitTestable(),
          220,
        );
        await tester.pumpAndSettle();
        expect(find.text('Hold to approve').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Hold to approve'));
        await tester.pump();
        expect(service.approvals, isEmpty);
        final held = await tester.startGesture(
          tester.getCenter(find.byType(HoldToApprove)),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await held.up();
        await tester.pumpAndSettle();
        expect(service.approvals, isEmpty);

        final recipients =
            (nativeReview['review'] as Map<String, dynamic>)['recipients']
                as List<dynamic>;
        for (var index = 0; index < recipients.length; index++) {
          final recipient = recipients[index] as Map<String, dynamic>;
          final address = find.text(recipient['address'] as String);
          await tester.scrollUntilVisible(address, -220);
          expect(address, findsOneWidget);
          expect(
            find.text(
              formatZat(recipient['amount_zat'] as int),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
        }
        expect(
          find.text(r'Second\u202erecipient', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text(
            'This is one transaction with several recipients. It is not an independent transaction batch. This offline signer cannot check the current chain height or whether inputs remain unspent.',
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        expect(
          find.text('0.00025000 ZEC', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('0.00625000 ZEC', skipOffstage: false),
          findsNWidgets(2),
        );
        expect(
          find.text('0.00500000 ZEC', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('Hold to approve', skipOffstage: false),
          findsOneWidget,
        );
        expect(service.approvals, isEmpty);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey captureKey,
  String filename,
) async {
  final boundary =
      captureKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final destination = File('../artifacts/flutter-captures/$filename');
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}
