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
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/desktop/device.dart';
import 'package:vizor_vault/desktop/main.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

final _binary = Platform.environment['VAULT_DEVICE_TEST_BINARY']!;
final _screen = GlobalKey();

final _messenger =
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
const _video = MethodChannel('vault.simulator/camera');
const _native = MethodChannel('com.keplr.vizor.vault/native');
const _appearance = MethodChannel('com.keplr.vizor.vault/app_appearance');
const _home = MethodChannel('com.keplr.vizor.vault/home_presentation');
String? _camera, _display, _selection;
bool _permitted = true, _stopAllowed = true;
int _starts = 0, _stops = 0;
const _ordinary = 'base-ordinary-ironwood';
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

Finder _control(String id) => find.byWidgetPredicate(
  (w) => w is Semantics && w.properties.identifier == id,
  description: id,
);

Future<void> _tap(WidgetTester tester, String id) async {
  final target = _control(id).hitTestable();
  await _until(tester, target);
  await tester.tap(target.first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _homeReady(WidgetTester tester) async {
  await _until(tester, find.byType(HomeContent));
  await _until(
    tester,
    _control(VaultSemanticIds.actionScanRequest).hitTestable(),
  );
  await tester.pump(const Duration(milliseconds: 900));
}

Future<void> _relocked(WidgetTester tester, Device original) async {
  for (var i = 0; !original.closed && i < 150; ++i) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  expect(original.closed, isTrue);
  await tester.pump();
  await _until(tester, find.byType(VaultPinKeypad));
}

Future<void> _message(WidgetTester tester, String method, Object? data) async {
  final encoded = _video.codec.encodeMethodCall(MethodCall(method, data));
  var finished = false;
  final pending = _messenger
      .handlePlatformMessage(_video.name, encoded, null)
      .then((reply) {
        if (reply != null) _video.codec.decodeEnvelope(reply);
        finished = true;
      });
  for (var i = 0; !finished && i < 180; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (!finished) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
  }
  expect(finished, isTrue);
  await pending;
}

Future<void> _openScanner(WidgetTester tester) async {
  await _homeReady(tester);
  await _tap(tester, VaultSemanticIds.actionScanRequest);
  final key = _control(VaultSemanticIds.homeUnlock);
  if (key.evaluate().isNotEmpty) {
    await tester.drag(key, const Offset(0, -300));
  }
  await _until(tester, find.byType(UnifiedScanScreen));
  if (!_permitted) return;
  for (var i = 0; _camera == null && i < 30; ++i) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(_camera, isNotNull);
  expect(_starts, _stops + 1);
  expect(find.text('Sample requests'), findsNothing);
  expect(find.text('Open request file'), findsNothing);
  await _message(tester, 'preview', {
    'id': _camera,
    'texture': 19,
    'width': 1280,
    'height': 720,
    'screen': true,
  });
  await tester.pump();
  expect(find.byType(Texture), findsOneWidget);
}

List<Uint8List> _frames(String name) {
  final directory = Platform.environment['VAULT_QR_TEST_ARTIFACTS']!;
  final frames =
      jsonDecode(File('$directory/$name-video.json').readAsStringSync())
          as List;
  return frames
      .map((f) => Uint8List.fromList((f as List).cast<int>()))
      .toList();
}

Future<void> _frame(WidgetTester tester, Uint8List bytes, {String? id}) =>
    _message(tester, 'frame', {'id': id ?? _camera, 'bytes': bytes});

Future<void> _scan(WidgetTester tester, String name) async {
  await _openScanner(tester);
  final frames = _frames(name);
  for (final frame in frames) {
    if (_camera == null) break;
    await _frame(tester, frame);
  }
  await _until(tester, find.byType(SlideToApprove));
  await tester.pump(const Duration(milliseconds: 600));
  expect(_camera, isNull);
  expect(_starts, _stops);
  expect(find.byType(Texture), findsNothing);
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
  await _until(tester, find.byType(VaultPinKeypad));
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
      await File(
        '$directory/$name.png',
      ).writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    _camera = _display = _selection = null;
    _starts = _stops = 0;
    _permitted = _stopAllowed = true;
    _messenger.setMockMethodCallHandler(_video, (call) async {
      switch (call.method) {
        case 'permission':
          return _permitted;
        case 'start':
          if (_camera != null) throw StateError('Camera already active');
          _starts++;
          _camera = call.arguments as String;
          return true;
        case 'stop':
          if (call.arguments != _camera) throw StateError('Wrong scan owner');
          _stops++;
          _camera = null;
          return _stopAllowed;
        default:
          throw MissingPluginException(call.method);
      }
    });
    _messenger.setMockMethodCallHandler(_appearance, (call) async {
      if (call.method == 'bootstrapPublicState') {
        return {
          'version': 1,
          'theme': 'system',
          'setupComplete': true,
          'pinShuffle': true,
          'vaultKeyboard': true,
        };
      }
      if (call.method == 'appAppearanceWrite') return call.arguments;
      throw MissingPluginException(call.method);
    });
    _messenger.setMockMethodCallHandler(
      _home,
      (call) async => {
        'version': 1,
        if (call.method == 'prepare') 'gyroscope': false,
      },
    );
    _messenger.setMockMethodCallHandler(_native, (call) async {
      final input = call.arguments;
      switch (call.method) {
        case 'networkState':
          return {'version': 1, 'network': 2, 'epoch': 2};
        case 'desktopSelection':
          _selection = input['session'];
          return null;
        case 'walletSelectionSession':
          return {'version': 1, 'session': _selection};
        case 'selectedWalletSummary':
          return {'version': 2, 'number': 1, 'count': 1};
        case 'oneTimeAddressVerificationRead':
          return {'version': 1, 'enabled': false};
        case 'autoLockRead':
          return {'version': 1, 'delaySeconds': 0};
        case 'beginQrPresentation':
          _display = input['id'];
          return {'version': 1, 'id': _display, 'status': 'active'};
        case 'endQrPresentation':
          if (_display == input['id']) _display = null;
          return {'version': 1, 'id': input['id'], 'status': 'ended'};
        default:
          throw MissingPluginException(call.method);
      }
    });
  });
  tearDown(() {
    for (final channel in [_video, _native, _appearance, _home]) {
      _messenger.setMockMethodCallHandler(channel, null);
    }
  });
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

  testWidgets('a partial PIN cannot survive loss of focus', (tester) async {
    await _withWindow(tester, (devices) async {
      await _until(tester, find.byType(VaultPinKeypad));
      await tester.tap(find.text('0'));
      await tester.pump(const Duration(milliseconds: 70));
      await tester.tap(find.text('1'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 160));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 500));
      await _pin(tester);
      await _homeReady(tester);
    });
  });

  testWidgets('mobile shell unlock and settings', (tester) async {
    await _withWindow(tester, (devices) async {
      await _until(tester, find.byType(CredentialRouteForm));
      await _capture(tester, 'unlock');
      await _pin(tester);
      await _homeReady(tester);
      expect(find.byType(ProductShell), findsOneWidget);
      await _capture(tester, 'home');
      await _tap(tester, VaultSemanticIds.settingsEntry);
      await _until(tester, find.byType(SettingsScreen));
      expect(find.text(devices.last.identity.shortId), findsOneWidget);
      expect(find.text('Couldn’t load. Tap to retry.'), findsNothing);
      await _capture(tester, 'settings');
      final session = devices.last.session;
      await _tap(tester, VaultSemanticIds.settingsName);
      await _until(tester, find.byType(EditableText));
      await tester.enterText(find.byType(EditableText).first, 'Travel');
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, VaultSemanticIds.settingsNameSave);
      await _until(
        tester,
        _control(VaultSemanticIds.settingsName).hitTestable(),
      );
      expect(find.text('Travel'), findsWidgets);
      expect(devices.last.session != session, isTrue);
      expect(devices.last.savedName, 'Travel');
      await _tap(tester, VaultSemanticIds.actionBack);
      await _homeReady(tester);
    });
  });
  testWidgets('mobile address switch and protected account export', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _homeReady(tester);
      await _tap(tester, VaultSemanticIds.homeShowMyAddress);
      await _until(tester, find.byType(ReceiveAddressScreen));
      await _until(tester, _matrix);
      await _capture(tester, 'address');
      await _tap(tester, VaultSemanticIds.receiveAddressPostQuantum);
      await _until(tester, _matrix);
      await _capture(tester, 'pq-address');
      await _tap(tester, VaultSemanticIds.actionClose);
      await _homeReady(tester);
      for (final keys in [false, true]) {
        await _tap(tester, VaultSemanticIds.homeConnectWallet);
        await _until(tester, _control(VaultSemanticIds.accountExportApprove));
        await _capture(tester, 'connect');
        // One switch chooses the optional keys; it is off by default.
        final chosen = tester
            .widget<Semantics>(
              _control(VaultSemanticIds.accountExportPostQuantum),
            )
            .properties
            .toggled;
        if (chosen != keys) {
          await _tap(tester, VaultSemanticIds.accountExportPostQuantum);
        }
        await _tap(tester, VaultSemanticIds.accountExportApprove);
        await _pin(tester);
        await _until(tester, find.byType(AccountScreen));
        await _until(tester, _matrix);
        expect(DesktopBinding.exchanging?.call(), isTrue);
        final player = tester.widget<QrFramePlayer>(
          find.byType(QrFramePlayer).first,
        );
        if (keys) {
          await _capture(tester, 'account-pq');
        } else {
          expect(player.frames, hasLength(2));
          final seen = <int>{};
          for (var i = 0; i < 20 && seen.length < 2; i++) {
            final paint =
                tester.widget<CustomPaint>(_matrix.first).painter!
                    as QrMatrixPainter;
            final index = player.frames.indexOf(paint.frame);
            expect(index, isNonNegative);
            if (seen.add(index)) {
              await _capture(tester, index == 0 ? 'account' : 'account-next');
            }
            await tester.pump(const Duration(milliseconds: 90));
          }
          expect(seen, hasLength(2));
        }
        await _tap(tester, VaultSemanticIds.accountExportHide);
        await _homeReady(tester);
        expect(_matrix, findsNothing);
        expect(devices.last.closed, isFalse);
      }
    });
  });

  testWidgets('mobile partial scan cancels and ignores obsolete sources', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _openScanner(tester);
      await _capture(tester, 'scan');
      final old = _camera!;
      await _tap(tester, VaultSemanticIds.requestCancel);
      await _homeReady(tester);
      expect(_camera, isNull);
      await _openScanner(tester);
      expect(_camera, isNot(old));
      await _message(tester, 'clear', _camera);
      expect(find.byType(Texture), findsNothing);
      await _message(tester, 'preview', {
        'id': _camera,
        'texture': 21,
        'width': 1920,
        'height': 1080,
        'screen': false,
      });
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 21);
      final first = _frames(_ordinary).first;
      await _frame(tester, first, id: old);
      final selected = find.byWidgetPredicate(
        (widget) =>
            widget is UnifiedScanScreen && widget.selectedController != null,
      );
      expect(selected, findsNothing);
      await _frame(tester, first);
      await _until(tester, selected);
      final owner = tester
          .widget<UnifiedScanScreen>(selected)
          .selectedController!;
      final received = owner.uniqueFragments;
      expect(received, greaterThan(0));
      await _frame(tester, first);
      expect(owner.uniqueFragments, received);
      await _capture(tester, 'partial');
      expect(find.byType(SlideToApprove), findsNothing);
      expect(_starts, 2);
      await _tap(tester, VaultSemanticIds.requestCancel);
      await _homeReady(tester);
      expect(devices.last.closed, isFalse);
      expect(_starts, _stops);
      expect(_display, isNull);
    });
  });

  testWidgets('denied permission never opens the camera', (tester) async {
    _permitted = false;
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _openScanner(tester);
      expect(_starts, 0);
      expect(find.byType(Texture), findsNothing);
      await _capture(tester, 'permission');
      await _tap(tester, VaultSemanticIds.requestCancel);
      await _homeReady(tester);
    });
  });

  testWidgets('cancel in the window picker retires one camera', (tester) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _openScanner(tester);
      await _message(tester, 'cancelled', _camera);
      await _homeReady(tester);
      expect(_camera, isNull);
      expect(_stops, 1);
      expect(devices.last.closed, isFalse);
    });
  });

  testWidgets('capture stop refusal never exposes a review', (tester) async {
    await _withWindow(tester, (devices) async {
      _stopAllowed = false;
      await _pin(tester);
      await _openScanner(tester);
      for (final frame in _frames(_ordinary)) {
        if (_camera == null) break;
        await _frame(tester, frame);
        expect(find.byType(SlideToApprove), findsNothing);
      }
      await _relocked(tester, devices.first);
      expect(_matrix, findsNothing);
    });
  });

  for (final surface in [
    'address',
    'partial',
    'review',
    'approval',
    'response',
  ]) {
    testWidgets(
      'hide and restore removes $surface before first resumed frame',
      (tester) async {
        await _withWindow(tester, (devices) async {
          await _pin(tester);
          if (surface == 'address') {
            await _homeReady(tester);
            await _tap(tester, VaultSemanticIds.homeShowMyAddress);
            await _until(tester, _matrix);
          } else if (surface == 'partial') {
            await _openScanner(tester);
            await _frame(tester, _frames(_ordinary).first);
            expect(DesktopBinding.exchanging?.call(), isTrue);
          } else {
            await _scan(tester, _ordinary);
            if (surface != 'review') await _slide(tester);
            if (surface == 'response') {
              await _pin(tester);
              await _until(tester, _matrix);
            }
          }
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(devices.first.closed, isTrue);
          expect(_matrix, findsNothing);
          expect(find.byType(SlideToApprove), findsNothing);
          expect(find.byType(Texture), findsNothing);
          expect(find.byType(SharedRequestScreen), findsNothing);
          expect(find.byType(ReceiveAddressScreen), findsNothing);
          await _until(tester, find.byType(VaultPinKeypad));
          expect(_camera, isNull);
          expect(_matrix, findsNothing);
        });
      },
    );
  }

  testWidgets('rejection and approval cancellation produce no QR', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _scan(tester, _ordinary);
      expect(DesktopBinding.exchanging?.call(), isFalse);
      expect(find.byType(VaultCloseButton), findsOneWidget);
      await _tap(tester, VaultSemanticIds.requestCancel);
      await _homeReady(tester);
      expect(_display, isNull);
      await _scan(tester, _ordinary);
      await _slide(tester);
      expect(DesktopBinding.exchanging?.call(), isFalse);
      await _tap(tester, VaultSemanticIds.actionCancel);
      await _relocked(tester, devices.first);
      expect(_display, isNull);
      expect(_matrix, findsNothing);
    });
  });

  testWidgets('wrong unlock PIN and explicit lock each retire the device', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester, wrong: true);
      await _relocked(tester, devices.first);
      expect(find.byType(HomeContent), findsNothing);
      await _pin(tester);
      await _homeReady(tester);
      final active = devices.last;
      await _tap(tester, VaultSemanticIds.settingsEntry);
      await _tap(tester, VaultSemanticIds.settingsLockWallet);
      await _relocked(tester, active);
    });
  });

  testWidgets('mobile scan, rendered review, approval and response', (
    tester,
  ) async {
    await _withWindow(tester, (devices) async {
      await _pin(tester);
      await _scan(tester, _ordinary);
      expect(find.text('Independent payment 1'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));
      await _capture(tester, 'review');
      await _slide(tester);
      await _capture(tester, 'approval');
      await _pin(tester);
      await _until(tester, _matrix);
      final controller = tester
          .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
          .controller;
      expect(controller.response?.frameCount, 1);
      expect(_display, controller.response!.displayId);
      expect(DesktopBinding.exchanging?.call(), isTrue);
      await _capture(tester, 'response');
      await tester.tap(find.byType(VaultButton).last);
      await _homeReady(tester);
      expect(devices.last.closed, isFalse);
    });
  });
  for (final name in const [
    'base-owned-sapling-ironwood',
    'base-external-sapling-ironwood',
    'voting-single',
    'voting-multi',
    'pq16',
  ]) {
    testWidgets('optical response for $name', (tester) async {
      await _withWindow(tester, (devices) async {
        await _pin(tester);
        await _scan(tester, name);
        if (name == 'voting-single') {
          await tester.pump(const Duration(milliseconds: 1100));
          await _capture(tester, 'voting');
        }
        await _slide(tester);
        await _pin(tester);
        await _until(tester, _matrix);
        final controller = tester
            .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
            .controller;
        expect(_display, controller.response!.displayId);
        if (name != 'pq16') {
          expect(controller.response!.frameCount, 1);
          await _capture(tester, name);
        } else {
          expect(controller.response!.frameCount, 142);
          // Capture a full cycle from the visible player. Never fetch the native
          // response directly or substitute the expected QR content for pixels.
          QrHelpPlayback player() =>
              tester.widget<QrHelpPlayback>(find.byType(QrHelpPlayback));
          for (
            var index = 0;
            index < controller.response!.frameCount;
            index++
          ) {
            for (
              var retry = 0;
              retry < 25 && player().index != index;
              retry++
            ) {
              await tester.pump(const Duration(milliseconds: 90));
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 10)),
              );
            }
            expect(player().playing, isTrue);
            expect(player().index, index);
            await _capture(tester, 'pq-$index');
          }
        }
        await tester.tap(find.byType(VaultButton).last);
        await _homeReady(tester);
        expect(_display, isNull);
      });
    });
  }
}

Future<void> _withWindow(
  WidgetTester tester,
  Future<void> Function(List<Device>) run,
) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(780, 1688);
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
