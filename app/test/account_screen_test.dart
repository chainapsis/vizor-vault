import 'package:vault/data/qr_lifetime.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/approval_gesture.dart';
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
    final signer = VaultController(CustodyObservationNative());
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
  testWidgets(
    'one authoritative account frame omits account playback controls',
    (tester) async {
      final source = fixture();
      source['frames'] = [(source['frames'] as List).first];
      final display = AccountDisplay.fromNative(
        source,
        lifetime: const TimedQrLifetime(Duration(seconds: 120)),
      );
      final account = RecordingAccountService()..onReveal = () async => display;
      final signer = VaultController(CustodyObservationNative());
      final controller = AppController(
        signer,
        passphraseService: PassphraseFake(),
        accountService: account,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
      );
      addTearDown(() async {
        controller.dispose();
        signer.dispose();
        await account.privacy.close();
      });
      await controller.refreshInventory();
      controller.openAccountReveal();
      controller.acknowledgeAccount(true);
      await controller.revealAccount();
      expect(display.frameCount, 1);

      await tester.pumpWidget(
        MaterialApp(home: AccountScreen(controller: controller)),
      );
      await tester.pumpAndSettle();

      final player = tester.widget<QrFramePlayer>(
        find.byType(QrFramePlayer).last,
      );
      expect(player.showControls, isFalse);
      expect(find.byKey(const ValueKey('qr-frame-controls')), findsNothing);
      expect(find.textContaining('Part '), findsNothing);
      expect(find.text('Pause'), findsNothing);
      expect(find.text('Next'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.closeAccountReveal();
      expect(display.isClosed, isTrue);
    },
  );
  for (final width in [308, 342, 272]) {
    testWidgets('actual Flutter QR raster is exported at $width logical pixels', (
      tester,
    ) async {
      final display = AccountDisplay.fromNative(
        fixture(),
        lifetime: const TimedQrLifetime(Duration(seconds: 120)),
      );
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
        final display = AccountDisplay.fromNative(
          fixture(),
          lifetime: const TimedQrLifetime(Duration(seconds: 120)),
        );
        account.onReveal = () async => display;
        final signer = VaultController(CustodyObservationNative());
        addTearDown(signer.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: VaultApp(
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
        await tester.scrollUntilVisible(
          find.textContaining('Anyone who copies this QR'),
          150,
        );
        await tester.pump();
        expect(
          find.textContaining(
            'Anyone who copies this QR keeps the same viewing access',
          ),
          findsOneWidget,
        );
        expect(find.text('Unified full viewing key'), findsNothing);
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(find.byTooltip('Close account QR'), findsNothing);
        final reveal = find.byType(SlideToApprove);
        expect(reveal.hitTestable(), findsOneWidget);
        expect(account.reveals, isEmpty);
        final before = tester.getRect(reveal);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -240));
        await tester.pumpAndSettle();
        expect(tester.getRect(reveal), before);
        final gesture = await dragApprovalPastVisualTrack(tester);
        expect(account.reveals, isEmpty);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(account.reveals, hasLength(1));
        expect(find.byType(QrFramePlayer), findsOneWidget);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
        await tester.pumpAndSettle();
        final qrPlate = find.descendant(
          of: find.byType(QrFramePlayer),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          ),
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('qr-plate-square')),
        );
        await tester.pumpAndSettle();
        final qrRect = tester.getRect(
          find.byKey(const ValueKey('qr-plate-square')),
        );
        final qrViewport = tester.getRect(
          find.ancestor(of: qrPlate, matching: find.byType(Scrollable)).first,
        );
        expect(qrRect.width, qrRect.height);
        expect(qrRect.top, greaterThanOrEqualTo(qrViewport.top));
        expect(qrRect.bottom, lessThanOrEqualTo(qrViewport.bottom));
        final bar = find.byKey(const ValueKey('qr-frame-controls'));
        await tester.ensureVisible(bar);
        await tester.pumpAndSettle();
        final plateRect = tester.getRect(
          find.byKey(const ValueKey('qr-plate-square')),
        );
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
        // The instruction immediately follows the playback controls.
        final direction = find.text(
          'Use your wallet app to scan this QR and connect your account.',
          skipOffstage: false,
        );
        expect(direction, findsOneWidget);
        final directionRect = tester.getRect(direction);
        expect(directionRect.overlaps(plateRect), isFalse);
        expect(directionRect.top, greaterThanOrEqualTo(barRect.bottom));
        await tester.ensureVisible(direction);
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel(
            'Use your wallet app to scan this QR and connect your account.',
          ),
          findsOneWidget,
        );
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
        await tester.pumpAndSettle();
        await _captureScreen(tester, captureKey, 'account-display-$suffix');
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
        expect(find.text('Ready to sign'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await account.privacy.close();
      },
    );
  }
}
