import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/review.dart';
import 'package:seal/main.dart';
import 'package:seal/ui/seal_controller.dart';

Map<String, dynamic> nativeReview({String? handle}) {
  final manifest = jsonDecode(
    File('../fixtures/ordinary-send/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  return {
    'ok': true,
    'handle': handle ?? List.filled(64, 'a').join(),
    'review': jsonDecode(
      File('../fixtures/ordinary-send/review.json').readAsStringSync(),
    ),
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
  };
}

class FakeNative implements NativeService {
  final calls = <Map<String, dynamic>>[];
  final opens = <Completer<Map<String, dynamic>>>[];
  bool delayOpen = false;

  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'open') {
      if (delayOpen) {
        final result = Completer<Map<String, dynamic>>();
        opens.add(result);
        return result.future;
      }
      return nativeReview();
    }
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async => {
    'platform': 'test',
    'status': 'unsupported',
    'physicalValidation': false,
    'details': ['Hardware protection is unavailable.'],
    'profiles': [],
  };
}

SealController controllerFor(FakeNative native) => SealController(
  native,
  fixtureLoader: () async => {'account': '00', 'request': '00'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fontDirectory = Platform.environment['SEAL_TEST_FONT_DIR'];
    if (fontDirectory == null) return;
    for (final entry in {
      'Roboto': 'Roboto-Regular.ttf',
      'MaterialIcons': 'MaterialIcons-Regular.otf',
    }.entries) {
      final loader = FontLoader(entry.key)
        ..addFont(
          Future.value(
            ByteData.sublistView(
              File('$fontDirectory/${entry.value}').readAsBytesSync(),
            ),
          ),
        );
      await loader.load();
    }
  });

  test(
    'review uses exact integer amounts and escapes control and bidi text',
    () {
      final response = nativeReview();
      final review = TransactionReview.fromNative(response);
      expect(review.external['amount_zat'], 200000);
      expect(formatZat(200000), '0.00200000 ZEC');
      expect(formatZat(1), '0.00000001 ZEC');
      expect(escapeControls('a\n\u202eb\u2066'), r'a\u000a\u202eb\u2066');
      expect(review.memoHex.length, 1024);
      expect(review.memoText, 'Seal G1 synthetic external memo');
      expect(
        () => review.external['address'] = 'changed',
        throwsUnsupportedError,
      );
    },
  );

  test('one pending review and cancellation discard its state', () async {
    final native = FakeNative();
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    await controller.loadRequest();
    expect(controller.review, isNotNull);
    await controller.loadRequest();
    expect(native.calls.where((c) => c['op'] == 'open').length, 1);
    await controller.cancel();
    expect(controller.review, isNull);
    expect(native.calls.last, {'op': 'reset'});
    await controller.probe();
    expect(controller.capabilities!['status'], 'unsupported');
  });

  test(
    'background drops a late open result and cancels its exact handle',
    () async {
      final native = FakeNative()..delayOpen = true;
      final controller = controllerFor(native);
      addTearDown(controller.dispose);
      final opening = controller.loadRequest();
      await Future<void>.delayed(Duration.zero);
      expect(native.opens.length, 1);
      await controller.cancel(background: true);
      native.opens.single.complete(nativeReview());
      await opening;
      expect(controller.covered, isTrue);
      expect(controller.review, isNull);
      expect(native.calls.last, {
        'op': 'cancel',
        'handle': List.filled(64, 'a').join(),
      });
    },
  );

  test('late old callback cannot replace a newer review', () async {
    final native = FakeNative()..delayOpen = true;
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    final old = controller.loadRequest();
    await Future<void>.delayed(Duration.zero);
    await controller.cancel();
    final current = controller.loadRequest();
    await Future<void>.delayed(Duration.zero);
    final newHandle = List.filled(64, 'b').join();
    native.opens[1].complete(nativeReview(handle: newHandle));
    await current;
    native.opens[0].complete(nativeReview());
    await old;
    expect(controller.review!.handle, newHandle);
    expect(native.calls.last['handle'], isNot(newHandle));
  });

  test('platform channel exposes only bounded non-secret commands', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final captured = <Map<String, dynamic>>[];
    messenger.setMockMethodCallHandler(PlatformNativeService.channel, (
      call,
    ) async {
      expect(call.method, 'nativeCall');
      final command = jsonDecode(
        utf8.decode(call.arguments as Uint8List),
      ) as Map<String, dynamic>;
      captured.add(command);
      return Uint8List.fromList(utf8.encode(jsonEncode({'ok': true})));
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformNativeService.channel,
        null,
      ),
    );
    final service = PlatformNativeService();
    await service.call({'op': 'reset'});
    expect(captured, [
      {'op': 'reset'},
    ]);
    await expectLater(
      service.call({'op': 'open', 'request': 'x' * (256 * 1024)}),
      throwsA(isA<NativeFailure>()),
    );
    expect(captured.length, 1);
  });

  testWidgets('native response latency does not extend the review deadline', (
    tester,
  ) async {
    final native = FakeNative()..delayOpen = true;
    final controller = controllerFor(native);
    addTearDown(controller.dispose);
    await tester.pumpWidget(SealApp(controller: controller));
    final opening = controller.loadRequest();
    await tester.pump();
    expect(native.opens.length, 1);
    await tester.pump(const Duration(seconds: 119));
    native.opens.single.complete(nativeReview());
    await opening;
    expect(controller.review, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.review, isNull);
  });

  testWidgets('timeout and app background clear the visible review', (
    tester,
  ) async {
    final controller = controllerFor(FakeNative());
    addTearDown(controller.dispose);
    await controller.loadRequest();
    await tester.pumpWidget(SealApp(controller: controller));
    await tester.pump(const Duration(seconds: 120));
    expect(controller.review, isNull);
    await controller.loadRequest();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('Review hidden'), findsOneWidget);
    expect(controller.review, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Load synthetic signing request'), findsOneWidget);
  });

  testWidgets(
    'full review remains inspectable at a narrow large-text viewport',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = controllerFor(FakeNative());
      addTearDown(controller.dispose);
      await controller.loadRequest();
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(SealApp(controller: controller));
      expect(
        MediaQuery.textScalerOf(tester.element(find.byType(ListView)))
            .scale(10),
        16,
      );
      final address = controller.review!.external['address'] as String;
      await tester.scrollUntilVisible(find.text(address), 200);
      expect(find.text(address), findsOneWidget);
      await tester.scrollUntilVisible(find.text('0.00010000 ZEC'), 200);
      expect(find.text('0.00010000 ZEC'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Inspect all 512 memo bytes'),
        200,
      );
      await tester.ensureVisible(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text(controller.review!.memoHex),
        200,
      );
      expect(find.text(controller.review!.memoHex), findsOneWidget);
      expect(tester.takeException(), isNull);
      await controller.cancel();
      await tester.pump();
    },
  );

  testWidgets('capture prototype home for visual inspection', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = controllerFor(FakeNative());
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: SealApp(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    final rendered =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final pixels = await rendered.toImage();
      final png = await pixels.toByteData(format: ui.ImageByteFormat.png);
      final destination = File('../artifacts/seal-home.png');
      await destination.parent.create(recursive: true);
      await destination.writeAsBytes(png!.buffer.asUint8List());
      pixels.dispose();
    });
    expect(tester.takeException(), isNull);
  });
}
