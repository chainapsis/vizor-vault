import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/desktop/account.dart';
import 'package:vizor_vault/desktop/device.dart';
import 'package:vizor_vault/desktop/main.dart';
import 'package:vizor_vault/desktop/pin.dart';
import 'package:vizor_vault/desktop/scan.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

final _binary = Platform.environment['VAULT_DEVICE_TEST_BINARY']!;
final _screen = GlobalKey();
const _window = MethodChannel('vault.simulator/request');
final _matrix = find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is QrMatrixPainter,
);

Future<void> _until(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 180; ++i) {
    await tester.pump(const Duration(milliseconds: 80));
    if (target.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 500));
      return;
    }
    // The Rust child and asset loader run on wall time. The app's animations,
    // focus, taps and drags live entirely inside the test binding.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(target, findsWidgets);
}

Future<void> _pin(WidgetTester tester, {bool wrong = false}) async {
  await _until(tester, find.byType(VaultPinKeypad));
  for (final digit in wrong ? [1, 1, 1, 1, 1, 1] : [0, 1, 2, 3, 4, 5]) {
    await tester.tap(find.text('$digit'));
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<void> _openScanner(WidgetTester tester) async {
  await _until(tester, find.byType(HomeContent));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pump(const Duration(milliseconds: 400));
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await _until(tester, find.byType(ScanPage));
}

Future<void> _scan(WidgetTester tester, String request) async {
  await _openScanner(tester);
  await tester.ensureVisible(find.text(request));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text(request));
  await _until(tester, find.byType(SlideToApprove));
  await tester.pump(const Duration(milliseconds: 600));
  final controller = tester
      .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
      .controller;
  expect(controller.canApprove, isTrue);
  expect(controller.response, isNull);
}

Future<void> _slide(WidgetTester tester) async {
  for (var i = 0; i < 10; ++i) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    tester.widget<SlideToApprove>(find.byType(SlideToApprove)).enabled,
    isTrue,
  );
  final track = tester.getRect(find.byType(SlideToApprove));
  final gesture = await tester.startGesture(
    track.centerLeft + const Offset(29, 0),
  );
  await tester.pump();
  await gesture.moveTo(track.centerRight - const Offset(15, 0));
  await tester.pump();
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 100));
  await _until(tester, find.byType(PinPage));
}

Future<void> _capture(WidgetTester tester, String name) async {
  final directory = Platform.environment['VAULT_QR_TEST_ARTIFACTS'];
  if (directory == null) return;
  final canvas =
      _screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await canvas.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$directory/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  String? display;
  setUp(() {
    display = null;
    messenger.setMockMethodCallHandler(_window, (call) async {
      switch (call.method) {
        case 'begin':
          display = call.arguments as String;
        case 'end':
          if (display == call.arguments) display = null;
        default:
          throw MissingPluginException(call.method);
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(_window, null));
  setUpAll(() async {
    // flutter_tester has no system font catalog. Match the macOS roles
    // without bundling or copying any system fonts into the application.
    for (final family in [
      'CupertinoSystemDisplay',
      'CupertinoSystemText',
      'Menlo',
    ]) {
      final file = File(
        '/System/Library/Fonts/${family == 'Menlo' ? 'Menlo.ttc' : 'SFNS.ttf'}',
      );
      final loader = FontLoader(family)
        ..addFont(file.readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
    final fonts =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    for (final family in fonts) {
      final loader = FontLoader(family['family'] as String);
      for (final face in family['fonts'] as List) {
        loader.addFont(rootBundle.load(face['asset'] as String));
      }
      await loader.load();
    }
  });
  test('accept only bounded byte arrays and erase the owned input', () {
    for (final value in [
      {},
      [],
      [[]],
      [
        [256],
      ],
      [
        [-1],
      ],
      [
        [1.0],
      ],
      [
        [true],
      ],
      ['reviewed'],
      [List.filled(maxFrameBytes + 1, 1)],
      List.filled(513, [1]),
    ]) {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(value)));
      expect(() => parseFrames(bytes), throwsFormatException);
      expect(bytes.every((e) => e == 0), isTrue);
    }
    final good = Uint8List.fromList(
      utf8.encode('{"frames":[[8,1,16,4,0,255]]}'),
    );
    final frames = parseFrames(good);
    expect(frames.single, [8, 1, 16, 4, 0, 255]);
    eraseFrames(frames);
    expect(frames.single.every((e) => e == 0), isTrue);
  });

  testWidgets(
    'public vault signs only after rendered review, slide and fresh PIN',
    (tester) async {
      await _withWindow(tester, (devices) async {
        await _until(tester, find.byType(VaultPinKeypad));
        await _capture(tester, 'unlock');
        await tester.tap(find.text('1'));
        await tester.pump();
        expect(
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
          1,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
          0,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pin(tester, wrong: true);
        await _until(
          tester,
          find.text('PIN refused. Use the public test PIN.'),
        );
        expect(devices.first.closed, isTrue);
        await _pin(tester);
        await _until(tester, find.byType(HomeContent));
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text('My address'));
        await _until(tester, find.byType(AddressPage));
        await _until(tester, _matrix);
        expect(
          tester.widget<QrFramePlayer>(find.byType(QrFramePlayer)).label,
          'Shielded address',
        );
        await tester.pump(const Duration(milliseconds: 500));
        await _capture(tester, 'address');
        await tester.tap(find.text('Post-quantum'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester.widget<QrFramePlayer>(find.byType(QrFramePlayer)).label,
          'Post-quantum address',
        );
        await tester.pump(const Duration(milliseconds: 500));
        await _capture(tester, 'pq-address');
        await tester.tap(find.text('Done'));
        await _until(tester, find.byType(HomeContent));
        await tester.tap(find.text('Connect Vizor Wallet'));
        await _pin(tester);
        await _until(tester, find.byType(AccountPage));
        await _until(tester, _matrix);
        final frames = tester
            .widget<QrFramePlayer>(find.byType(QrFramePlayer))
            .frames;
        expect(frames, hasLength(2));
        final captured = <int>{};
        for (var i = 0; i < 2; i++) {
          final qr =
              tester.widget<CustomPaint>(_matrix.first).painter!
                  as QrMatrixPainter;
          final index = frames.indexOf(qr.frame);
          expect(index, isNonNegative);
          expect(captured.add(index), isTrue);
          await _capture(tester, index == 0 ? 'account' : 'account-next');
          await tester.pump(const Duration(milliseconds: 500));
        }
        await tester.tap(find.text('Done'));
        await _scan(tester, 'Send payment');
        expect(find.text('Independent payment 1'), findsOneWidget);
        await _capture(tester, 'review');
        await _slide(tester);
        await _capture(tester, 'approval');
        await _pin(tester);
        await _until(tester, _matrix);
        final controller = tester
            .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
            .controller;
        expect(controller.response?.frameCount, 1);
        expect(display, controller.response!.displayId);
        await _capture(tester, 'response');
        await tester.tap(find.byType(VaultButton).last);
        await _until(tester, find.byType(HomeContent));
        expect(devices.last.closed, isFalse);
        expect(display, isNull);
        final unlocked = devices.last;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await _until(tester, find.text('Unlock the public Testnet vault'));
        expect(unlocked.closed, isTrue);
      });
    },
  );

  testWidgets('cancel partial scan, reject review and cancel a fresh prompt', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      final input = jsonDecode(
        await rootBundle.loadString(
          'assets/requests/base-ordinary-ironwood.json',
        ),
      );
      final frames = input['frames'] as List;
      expect(frames.length, greaterThan(1));
      var supplied = [frames.first];
      messenger.setMockMethodCallHandler(_window, (call) async {
        expect(call.method, 'pick');
        return Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'frames': supplied,
              'review': 'untrusted',
              'approval': true,
            }),
          ),
        );
      });
      await _pin(tester);
      await _openScanner(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await _capture(tester, 'scan');
      await tester.tap(find.text('Open request file'));
      await _until(tester, find.text('Open more frames'));
      await tester.pump(const Duration(milliseconds: 600));
      await _capture(tester, 'partial');
      expect(find.byType(SlideToApprove), findsNothing);
      await tester.tap(find.text('Cancel scan'));
      await _until(tester, find.byType(PinPage));
      expect(devices.first.closed, isTrue);
      await _pin(tester);
      await _openScanner(tester);
      await tester.tap(find.text('Open request file'));
      await _until(tester, find.text('Open more frames'));
      supplied = frames.skip(1).toList();
      await tester.tap(find.text('Open more frames'));
      await _until(tester, find.byType(SlideToApprove));
      expect(find.text('untrusted'), findsNothing);
      expect(find.text('Independent payment 1'), findsOneWidget);
      expect(_matrix, findsNothing);
      await tester.tap(find.byType(VaultCloseButton).first);
      await _until(tester, find.byType(HomeContent));
      expect(devices.last.closed, isFalse);
      await _scan(tester, 'Delegate voting power');
      final voting =
          tester
                  .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
                  .controller
                  .review
              as SharedRoundReviewReady;
      expect(voting.review.isPayment, isFalse);
      await _capture(tester, 'voting');
      await _slide(tester);
      final signingDevice = devices.last;
      await tester.binding.handlePopRoute();
      await _until(tester, find.text('Signing cancelled.'));
      expect(signingDevice.closed, isTrue);
      expect(_matrix, findsNothing);
    });
  });

  for (final page in ['address', 'account', 'review', 'approval', 'response']) {
    testWidgets('a hidden $page cannot repaint on the first resumed frame', (
      tester,
    ) async {
      await _withWindow(tester, (devices) async {
        await _pin(tester);
        if (page == 'address' || page == 'account') {
          await _until(tester, find.byType(HomeContent));
          await tester.pump(const Duration(seconds: 1));
          await tester.tap(
            find.text(
              page == 'address' ? 'My address' : 'Connect Vizor Wallet',
            ),
          );
          if (page == 'account') await _pin(tester);
          await _until(tester, _matrix);
        } else {
          await _scan(tester, 'Send payment');
          if (page != 'review') await _slide(tester);
          if (page == 'response') {
            await _pin(tester);
            await _until(tester, _matrix);
            expect(display, isNotNull);
          }
        }

        final old = devices.last;
        final change = tester.binding.handleAppLifecycleStateChanged;
        change(AppLifecycleState.inactive);
        change(AppLifecycleState.hidden);
        expect(old.closed, isTrue);
        change(AppLifecycleState.inactive);
        change(AppLifecycleState.resumed);
        // The first repaint must be clean, before any reverse animation ends.
        await tester.pump();
        expect(_matrix, findsNothing);
        expect(find.byType(AddressPage), findsNothing);
        expect(find.byType(AccountPage), findsNothing);
        expect(find.byType(SharedRequestScreen), findsNothing);
        expect(find.text('To sign 0.002 TAZ'), findsNothing);
        await _until(tester, find.text('Unlock the public Testnet vault'));
        expect(devices.last, isNot(same(old)));
        expect(display, isNull);
      });
    });
  }

  testWidgets('a refused approval closes the device in a compact window', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      tester.view.physicalSize = const Size(720, 1200);
      await _pin(tester);
      await _scan(tester, 'Send payment');
      final before = devices.last;
      await _slide(tester);
      await _pin(tester, wrong: true);
      await _until(tester, find.text('PIN refused. Use the public test PIN.'));
      expect(before.closed, isTrue);
      expect(_matrix, findsNothing);
      expect(find.byType(SharedRequestScreen), findsNothing);
    });
  });

  for (final (caseName, label) in const [
    ('base-owned-sapling-ironwood', 'Move to my Sapling address'),
    ('base-external-sapling-ironwood', 'Send to a Sapling address'),
    ('voting-single', 'Delegate voting power'),
    ('voting-multi', 'Delegate multiple votes'),
  ]) {
    testWidgets('verify rendered response for $caseName', (tester) async {
      await _withWindow(tester, (devices) async {
        await _pin(tester);
        await _scan(tester, label);
        await _slide(tester);
        await _pin(tester);
        await _until(tester, _matrix);
        final controller = tester
            .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
            .controller;
        expect(controller.response?.frameCount, 1);
        await _capture(tester, caseName);
        await tester.tap(find.byType(VaultButton).last);
        await _until(tester, find.byType(HomeContent));
      });
    });
  }
  testWidgets('post-quantum response plays successive signed frames', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _scan(tester, 'Post-quantum payment');
      await _slide(tester);
      await _pin(tester);
      await _until(tester, _matrix);
      final controller = tester
          .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
          .controller;
      expect(controller.response?.frameCount, 142);
      expect(controller.response?.repairFrameCount, 142);
      // Capture a full cycle from the visible player. Never fetch the native
      // response directly or substitute the expected QR content for pixels.
      QrHelpPlayback player() =>
          tester.widget<QrHelpPlayback>(find.byType(QrHelpPlayback));
      for (var index = 0; index < controller.response!.frameCount; index++) {
        for (var retry = 0; retry < 25 && player().index != index; retry++) {
          await tester.pump(const Duration(milliseconds: 90));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(player().playing, isTrue);
        expect(player().index, index);
        await _capture(tester, 'pq-$index');
      }
      await tester.tap(find.byType(VaultButton).last);
      await _until(tester, find.byType(HomeContent));
    });
  });
}

Future<void> _withWindow(
  WidgetTester tester,
  Future<void> Function(List<Device>) run,
) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(824, 1632);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final devices = <Device>[];
  await tester.pumpWidget(
    RepaintBoundary(
      key: _screen,
      child: Simulator(
        prepare: () async {
          final device = await Device.prepare(executable: _binary);
          devices.add(device);
          return device;
        },
      ),
    ),
  );
  try {
    await run(devices);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    // A cancelled approval waits for the hidden frame and then one event
    // turn to retire any finish reply already in flight.
    await tester.pump(Duration.zero);
    debugDefaultTargetPlatformOverride = null;
    for (final device in devices) {
      await tester.runAsync(device.close);
    }
  }
}
