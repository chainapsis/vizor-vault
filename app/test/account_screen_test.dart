import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/seal_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';

Future<void> _captureScreen(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async {
  expect(tester.takeException(), isNull);
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final path = File('../artifacts/flutter-captures/$name.png');
    await path.parent.create(recursive: true);
    await path.writeAsBytes(png!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    final mono = FontLoader('Geist Mono')
      ..addFont(rootBundle.load('assets/fonts/GeistMono-Regular.ttf'));
    final serif = FontLoader('Young Serif')
      ..addFont(rootBundle.load('assets/fonts/YoungSerif-Regular.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), mono.load(), serif.load(), icons.load()]);
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final width in [308, 342, 272]) {
    testWidgets('actual Flutter QR raster is exported at $width logical pixels', (
      tester,
    ) async {
      final display = AccountDisplay.fromNative(fixture());
      addTearDown(display.close);
      final key = GlobalKey();
      for (var index = 0; index < display.frames.length; index++) {
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox.square(
                  dimension: width.toDouble(),
                  child: CustomPaint(
                    painter: QrMatrixPainter(display.frames[index]),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final path = File(
            '../artifacts/account-qr/flutter-$width/frame-${index.toString().padLeft(3, '0')}.png',
          );
          await path.parent.create(recursive: true);
          await path.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }
  for (final size in [
    const Size(390, 844),
    const Size(320, 740),
    const Size(320, 568),
  ]) {
    testWidgets(
      'account warning, animated QR, hide and unmount work at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final narrow = size.width == 320;
        tester.platformDispatcher.platformBrightnessTestValue = narrow
            ? Brightness.light
            : Brightness.dark;
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final captureKey = GlobalKey();
        final suffix = narrow
            ? (size.height == 568 ? '320-short-200-light' : '320-200-light')
            : '390-dark';
        final account = RecordingAccountService();
        final display = AccountDisplay.fromNative(fixture());
        account.onReveal = () async => display;
        final signer = SealController(CustodyObservationNative());
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: SealApp(
              controller: signer,
              accountService: account,
              vaultService: MemoryVaultService(
                state: VaultState.locked,
                profile: RecoveryProfile.androidStrongBox.wireId,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Show account QR'), 200);
        await Scrollable.ensureVisible(
          tester.element(find.text('Show account QR')),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Show account QR'));
        await tester.pumpAndSettle();
        await _captureScreen(tester, captureKey, 'account-warning-$suffix');
        expect(
          find.textContaining(
            'Anyone who copies this viewing key keeps the same access',
          ),
          findsOneWidget,
        );
        expect(find.text('Unified full viewing key'), findsNothing);
        await tester.scrollUntilVisible(find.byType(CheckboxListTile), 150);
        await tester.ensureVisible(find.byType(CheckboxListTile));
        await tester.pumpAndSettle();
        if (narrow &&
            find
                .byKey(const ValueKey('scroll-bottom-fade'))
                .evaluate()
                .isNotEmpty) {
          final acknowledgement = tester.getRect(
            find.text('I understand this shares viewing access'),
          );
          final fade = tester.getRect(
            find.byKey(const ValueKey('scroll-bottom-fade')),
          );
          expect(acknowledgement.bottom, lessThanOrEqualTo(fade.top));
        }
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Reveal account QR'),
              )
              .onPressed,
          isNull,
        );
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump();
        await tester.tap(find.text('Reveal account QR'));
        await tester.pumpAndSettle();
        expect(account.reveals, hasLength(1));
        expect(find.byType(QrFramePlayer), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, 1000));
        await tester.pumpAndSettle();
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
        await _captureScreen(tester, captureKey, 'account-display-$suffix');
        await tester.scrollUntilVisible(find.text('Scan with Vizor'), 150);
        expect(find.text('Scan with Vizor'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining('cannot determine the wallet birthday'),
          150,
        );
        expect(
          find.textContaining('cannot determine the wallet birthday'),
          findsOneWidget,
        );
        expect(find.text('Viewing key · shielded account'), findsNothing);
        await tester.scrollUntilVisible(find.text('Next frame'), -150);
        final previousFrame = tester
            .widget<Text>(find.textContaining(RegExp(r'^Frame [12] of 2$')))
            .data;
        await tester.tap(find.text('Next frame'));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.textContaining(RegExp(r'^Frame [12] of 2$')))
              .data,
          isNot(previousFrame),
        );
        await tester.scrollUntilVisible(find.text('Hide account QR'), 200);
        await tester.tap(find.text('Hide account QR'));
        await tester.pumpAndSettle();
        expect(display.isClosed, isTrue);
        expect(account.cancellations, account.reveals);
        expect(find.text('Sign a payment'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await account.privacy.close();
      },
    );
  }
}
