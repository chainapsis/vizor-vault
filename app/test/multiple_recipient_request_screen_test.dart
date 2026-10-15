import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/haze_components.dart';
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
        final parsedReview = TransactionReview.fromNative(nativeReview);
        cameraResult!(nativeReview);
        await tester.pumpAndSettle();

        expect(find.text('Review recipients'), findsOneWidget);
        expect(
          find.text('One transaction'),
          scale == 1.0 ? findsNWidgets(2) : findsOneWidget,
        );
        expect(
          find.text('3 recipients'),
          scale == 1.0 ? findsNWidgets(2) : findsOneWidget,
        );
        expect(find.text('Recipient total'), findsNothing);
        expect(find.text('0.00600000 ZEC'), findsNothing);
        expect(find.text('From Account\u00A00'), findsOneWidget);
        expect(find.text('Selected input'), findsOneWidget);
        expect(find.text('Input pool · Ironwood'), findsOneWidget);
        expect(find.text('Recipient output · Ironwood'), findsOneWidget);
        expect(find.text('Change output · Ironwood'), findsOneWidget);
        expect(find.text('Network fee'), findsOneWidget);
        expect(find.text('Change retained'), findsOneWidget);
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
              const ValueKey('value-flow-source'),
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

        final semantics = tester.ensureSemantics();
        try {
          final source = find.byKey(const ValueKey('value-flow-source'));
          expect(source, findsOneWidget);
          expect(
            tester.getSemantics(source).getSemanticsData().label,
            'From Account 0, selected input 0.01125000 ZEC, input pool Ironwood',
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
        expect(find.text('Hold to sign').hitTestable(), findsOneWidget);
        expect(
          find.byKey(const ValueKey('expanded-review-decision-dock')),
          findsOneWidget,
        );
        if (scale != 1.0) {
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('expanded-review-decision-flow')),
            240,
          );
          await tester.pumpAndSettle();
        }
        expect(find.text('Total leaving Account\u00A00'), findsOneWidget);
        await tester.tap(find.text('Hold to sign'));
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
          final amount = formatZat(recipient['amount_zat'] as int);
          expect(
            tester
                .widget<Semantics>(
                  find.byKey(ValueKey('value-flow-recipient-summary-$index')),
                )
                .properties
                .label,
            'Recipient ${index + 1}, $amount',
          );
          expect(
            tester
                .widget<Text>(
                  find.byKey(ValueKey('value-flow-recipient-number-$index')),
                )
                .textSpan!
                .toPlainText(),
            amount.replaceFirst(' ZEC', ''),
          );
          if (index > 0) {
            final role = find.byKey(
              ValueKey('value-flow-recipient-role-$index'),
            );
            await Scrollable.ensureVisible(
              tester.element(role),
              alignment: 0.5,
              duration: Duration.zero,
            );
            await tester.pump();
            await tester.tap(role);
            await tester.pumpAndSettle();
          }
          final address = _chunked(recipient['address'] as String);
          await tester.scrollUntilVisible(address, -220);
          expect(address, findsOneWidget);
          final memo = find.byKey(ValueKey('value-flow-recipient-memo-$index'));
          await Scrollable.ensureVisible(
            tester.element(memo),
            alignment: 0.5,
            duration: Duration.zero,
          );
          await tester.pump();
          final memoTitle = find.descendant(
            of: memo,
            matching: find.text('Memo'),
          );
          await tester.tap(memoTitle);
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: memo,
              matching: find.text(parsedReview.recipientMemoText(index)),
            ),
            findsOneWidget,
          );
          final bytes = find.byKey(
            ValueKey('value-flow-recipient-memo-bytes-$index'),
          );
          await Scrollable.ensureVisible(
            tester.element(bytes),
            alignment: 0.5,
            duration: Duration.zero,
          );
          await tester.pump();
          final bytesTitle = find.descendant(
            of: bytes,
            matching: find.text('Inspect memo bytes'),
          );
          await tester.tap(bytesTitle);
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: bytes,
              matching: find.text(parsedReview.recipientMemoHex(index)),
            ),
            findsOneWidget,
          );
          await Scrollable.ensureVisible(
            tester.element(bytesTitle),
            alignment: 0.5,
            duration: Duration.zero,
          );
          await tester.pump();
          await tester.tap(bytesTitle);
          await tester.pumpAndSettle();
          await Scrollable.ensureVisible(
            tester.element(memoTitle),
            alignment: 0.5,
            duration: Duration.zero,
          );
          await tester.pump();
          await tester.tap(memoTitle);
          await tester.pumpAndSettle();
          if (index > 0) {
            final role = find.byKey(
              ValueKey('value-flow-recipient-role-$index'),
            );
            await Scrollable.ensureVisible(
              tester.element(role),
              alignment: 0.5,
              duration: Duration.zero,
            );
            await tester.pump();
            await tester.tap(role);
            await tester.pumpAndSettle();
          }
        }
        await tester.scrollUntilVisible(
          find.byType(HoldToApprove).hitTestable(),
          220,
        );
        await tester.pumpAndSettle();
        if (scale != 1.0) {
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('expanded-review-decision-flow')),
            220,
          );
          await tester.pumpAndSettle();
        }
        expect(
          find.text(
            'This offline signer cannot check the current chain height or whether inputs remain unspent.',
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
          findsOneWidget,
        );
        expect(
          find.text('0.00500000 ZEC', skipOffstage: false),
          findsOneWidget,
        );
        expect(find.text('Hold to sign', skipOffstage: false), findsOneWidget);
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

Finder _chunked(String value) => find.byWidgetPredicate(
  (widget) => widget is HazeChunkedValue && widget.value == value,
);
