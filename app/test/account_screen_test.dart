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
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/account_screen.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/seal_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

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
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await Future.wait([geist.load(), mono.load(), icons.load()]);
  });
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.chainapsis.seal/native'),
      (call) async {
        final arguments = Map<String, dynamic>.from(call.arguments as Map);
        return switch (call.method) {
          'beginQrPresentation' => {
            'version': 1,
            'id': arguments['id'],
            'status': 'active',
          },
          'endQrPresentation' => {
            'version': 1,
            'id': arguments['id'],
            'status': 'ended',
          },
          _ => throw MissingPluginException(),
        };
      },
    );
  });
  tearDown(
    () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.chainapsis.seal/native'),
      null,
    ),
  );
  testWidgets('account reveal failure is exposed as a live status', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final account = RecordingAccountService();
    final signer = SealController(CustodyObservationNative());
    final controller = AppController(
      signer,
      passphraseService: PassphraseFake(),
      accountService: account,
      initialStage: AppStage.accountReveal,
    )..accountMessage = 'The account could not be revealed.';

    await tester.pumpWidget(
      MaterialApp(home: AccountScreen(controller: controller)),
    );
    await tester.scrollUntilVisible(
      find.text('The account could not be revealed.'),
      120,
    );
    await tester.pump();

    expect(
      tester.getSemantics(find.byKey(const ValueKey('account-reveal-status'))),
      isSemantics(
        label: 'The account could not be revealed.',
        isLiveRegion: true,
      ),
    );

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    signer.dispose();
    await account.privacy.close();
    semantics.dispose();
  });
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
              passphraseService: PassphraseFake(),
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
        await tester.scrollUntilVisible(find.text('Connect a wallet app'), 200);
        await Scrollable.ensureVisible(
          tester.element(find.text('Connect a wallet app')),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Connect a wallet app'));
        await tester.pumpAndSettle();
        await _captureScreen(tester, captureKey, 'account-warning-$suffix');
        expect(
          find.textContaining(
            'Anyone who copies this viewing key keeps the same access',
          ),
          findsOneWidget,
        );
        expect(find.text('Unified full viewing key'), findsNothing);
        final consent = find.byType(CheckboxListTile);
        final reveal = find.widgetWithText(FilledButton, 'Show account QR');
        expect(consent.hitTestable(), findsOneWidget);
        expect(
          find.ancestor(of: consent, matching: find.byType(HazeActionDock)),
          findsOneWidget,
        );
        final consentRect = tester.getRect(consent);
        expect(tester.getRect(reveal).top - consentRect.bottom, closeTo(8, .1));
        await tester.drag(find.byType(ListView), const Offset(0, -240));
        await tester.pumpAndSettle();
        expect(tester.getRect(consent), consentRect);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Show account QR'),
              )
              .onPressed,
          isNull,
        );
        await tester.tap(consent);
        await tester.pump();
        await tester.tap(find.text('Show account QR'));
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
        final bar = find.byKey(const ValueKey('qr-frame-controls'));
        await tester.ensureVisible(bar);
        await tester.pumpAndSettle();
        final plateRect = tester.getRect(qrPlate);
        final barRect = tester.getRect(bar);
        expect(plateRect.size, qrRect.size);
        expect(barRect.width, closeTo(plateRect.width, 1));
        expect(barRect.left, closeTo(plateRect.left, 1));
        expect(barRect.top, greaterThanOrEqualTo(plateRect.bottom));
        expect(
          find.textContaining(RegExp(r'^Part [12] of 2$')),
          findsOneWidget,
        );
        for (final key in ['qr-frame-play-pause', 'qr-frame-next']) {
          final button = tester.getRect(find.byKey(ValueKey(key)));
          expect(button.width, greaterThanOrEqualTo(48), reason: key);
          expect(button.height, greaterThanOrEqualTo(48), reason: key);
          expect(button.overlaps(plateRect), isFalse, reason: key);
        }
        // Rendered order below the plate: control bar, direction label,
        // heading. Off-viewport list children keep valid layout rects.
        final direction = find.byType(HazeDirectionLabel, skipOffstage: false);
        final heading = find.text(
          'Scan with your wallet app',
          skipOffstage: false,
        );
        expect(direction, findsOneWidget);
        expect(
          tester.widget<HazeDirectionLabel>(direction).direction,
          HazeDirection.toWalletApp,
        );
        final directionRect = tester.getRect(direction);
        expect(directionRect.overlaps(plateRect), isFalse);
        expect(directionRect.top, greaterThanOrEqualTo(barRect.bottom));
        expect(
          directionRect.bottom,
          lessThanOrEqualTo(tester.getRect(heading).top),
        );
        await tester.ensureVisible(direction);
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('To your wallet app'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, 1000));
        await tester.pumpAndSettle();
        await _captureScreen(tester, captureKey, 'account-display-$suffix');
        await tester.scrollUntilVisible(
          find.text('Scan with your wallet app'),
          150,
        );
        expect(find.text('Scan with your wallet app'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining(
            'does not know when this wallet was first created',
          ),
          150,
        );
        expect(
          find.textContaining(
            'does not know when this wallet was first created',
          ),
          findsOneWidget,
        );
        expect(find.text('Viewing key · shielded account'), findsNothing);
        await tester.scrollUntilVisible(find.text('Next'), -150);
        // Lay out the final ensureVisible jump before reading the bar.
        await tester.pump();
        final previousFrame = tester
            .widget<Text>(find.textContaining(RegExp(r'^Part [12] of 2$')))
            .data;
        await tester.tap(find.text('Next'));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.textContaining(RegExp(r'^Part [12] of 2$')))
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
