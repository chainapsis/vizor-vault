import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/widgets/qr_camera.dart';

const _coverKey = ValueKey('qr-camera-first-frame-cover');
const _codec = StandardMethodCodec();

class _CameraPlatform {
  _CameraPlatform(this.tester, this.platform);

  final WidgetTester tester;
  final TargetPlatform platform;
  final ids = <int>[];
  final calls = <MethodCall>[];
  final results = <Map<String, dynamic>>[];
  final handle = ValueNotifier('a' * 64);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> mount({bool reduced = false, Future<void>? start}) async {
    expect(defaultTargetPlatform, platform);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final id = (call.arguments as Map)['id'] as int;
        ids.add(id);
        messenger.setMockMethodCallHandler(
          MethodChannel('com.keplr.vizor.vault/qr-camera/$id'),
          (call) async {
            calls.add(call);
            if (call.method == 'start') await start;
            return null;
          },
        );
      }
      return null;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      for (final id in ids) {
        messenger.setMockMethodCallHandler(
          MethodChannel('com.keplr.vizor.vault/qr-camera/$id'),
          null,
        );
      }
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      handle.dispose();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: SizedBox.square(
              dimension: 240,
              child: ValueListenableBuilder(
                valueListenable: handle,
                builder: (_, value, _) => QrCamera(
                  key: const ValueKey('stable-camera'),
                  handle: value,
                  onResult: results.add,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(ids, hasLength(1));
    expect(calls.where((call) => call.method == 'start'), hasLength(1));
  }

  double get opacity =>
      tester.widget<FadeTransition>(find.byKey(_coverKey)).opacity.value;

  Future<void> emit(Object? payload, {String method = 'firstVideoFrame'}) =>
      messenger.handlePlatformMessage(
        'com.keplr.vizor.vault/qr-camera/${ids.single}',
        _codec.encodeMethodCall(MethodCall(method, payload)),
        (_) {},
      );

  Future<void> firstFrame() => emit({'version': 1, 'viewId': ids.single});
}

void main() {
  testWidgets(
    'replacement view owns results and synthetic delayed start errors',
    (tester) async {
      final start = Completer<void>();
      final camera = _CameraPlatform(tester, TargetPlatform.iOS);
      await camera.mount(start: start.future);
      final oldId = camera.ids.single;
      final nextId = oldId + 1;
      final channel = MethodChannel('com.keplr.vizor.vault/qr-camera/$nextId');
      camera.messenger.setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        camera.messenger.setMockMethodCallHandler(channel, null);
      });
      tester.widget<UiKitView>(find.byType(UiKitView)).onPlatformViewCreated!(
        nextId,
      );
      await tester.pump();
      await camera.emit(null, method: 'result');
      start.completeError(PlatformException(code: 'replaced'));
      await tester.pump();
      expect(camera.results, isEmpty);
      expect(camera.calls.where((call) => call.method == 'stop'), hasLength(1));
      await camera.messenger.handlePlatformMessage(
        channel.name,
        _codec.encodeMethodCall(
          MethodCall('result', Uint8List.fromList(utf8.encode('{"ok":true}'))),
        ),
        (_) {},
      );
      expect(camera.results, [
        {'ok': true},
      ]);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    void platformTest(
      String name,
      Future<void> Function(WidgetTester) callback,
    ) =>
        testWidgets(name, callback, variant: TargetPlatformVariant({platform}));

    platformTest('$platform waits for a real event then reveals over140ms', (
      tester,
    ) async {
      final camera = _CameraPlatform(tester, platform);
      await camera.mount();
      await tester.pump(const Duration(seconds: 2));
      expect(camera.opacity, 1);
      expect(camera.results, isEmpty);
      await camera.firstFrame();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(camera.opacity, closeTo(.5, .01));
      await tester.pump(const Duration(milliseconds: 70));
      expect(camera.opacity, 0);
      expect(camera.results, isEmpty);
      expect(camera.ids, hasLength(1));
    });

    platformTest(
      '$platform drops malformed view events without result routing',
      (tester) async {
        final camera = _CameraPlatform(tester, platform);
        await camera.mount();
        for (final payload in [
          null,
          {'version': 2, 'viewId': camera.ids.single},
          {'version': 1, 'viewId': camera.ids.single + 1},
          {'version': 1, 'viewId': '${camera.ids.single}'},
          {'version': 1.0, 'viewId': camera.ids.single},
          {'version': 1, 'viewId': camera.ids.single, 'extra': true},
        ]) {
          await camera.emit(payload);
          await tester.pump(const Duration(milliseconds: 200));
          expect(camera.opacity, 1);
          expect(camera.results, isEmpty);
        }
        await camera.emit(
          Uint8List.fromList(utf8.encode('{"ok":true}')),
          method: 'result',
        );
        expect(camera.results, [
          {'ok': true},
        ]);
        expect(camera.opacity, 1);
      },
    );

    platformTest('$platform keeps one view and fade across consumer handoff', (
      tester,
    ) async {
      final camera = _CameraPlatform(tester, platform);
      await camera.mount();
      final view = platform == TargetPlatform.iOS
          ? find.byType(UiKitView)
          : find.byType(PlatformViewLink);
      final before = tester.state(view);
      await camera.firstFrame();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      camera.handle.value = 'b' * 64;
      await tester.pump();
      await camera.firstFrame();
      await tester.pump(const Duration(milliseconds: 90));
      expect(camera.opacity, 0);
      await camera.emit(
        Uint8List.fromList(utf8.encode('{"ok":true}')),
        method: 'result',
      );
      expect(camera.results, [
        {'ok': true},
      ]);
      expect(tester.state(view), same(before));
      expect(camera.ids, hasLength(1));
      expect(camera.calls.where((c) => c.method == 'stop'), isEmpty);
    });

    platformTest('$platform reduced motion still waits for first video', (
      tester,
    ) async {
      final camera = _CameraPlatform(tester, platform);
      await camera.mount(reduced: true);
      expect(camera.opacity, 1);
      await camera.firstFrame();
      await tester.pump();
      expect(camera.opacity, 0);
    });

    platformTest('$platform transient inactivity preserves the same preview', (
      tester,
    ) async {
      final camera = _CameraPlatform(tester, platform);
      await camera.mount();
      await camera.firstFrame();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(camera.opacity, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(camera.opacity, 0);
      expect(camera.ids, hasLength(1));
      expect(camera.results, isEmpty);
    });

    platformTest('$platform defers a current event but retires on background', (
      tester,
    ) async {
      final camera = _CameraPlatform(tester, platform);
      await camera.mount();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await camera.firstFrame();
      await tester.pump(const Duration(milliseconds: 200));
      expect(camera.opacity, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(camera.opacity, closeTo(.5, .01));
      await tester.pump(const Duration(milliseconds: 70));
      expect(camera.opacity, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(camera.opacity, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await camera.firstFrame();
      await tester.pump(const Duration(milliseconds: 200));
      expect(camera.opacity, 1);
      expect(camera.results, isEmpty);
    });

    platformTest(
      '$platform ignores results and synthetic start failure after background',
      (tester) async {
        final start = Completer<void>();
        final camera = _CameraPlatform(tester, platform);
        await camera.mount(start: start.future);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await camera.emit(
          Uint8List.fromList(utf8.encode('{"ok":true}')),
          method: 'result',
        );
        await camera.emit(null, method: 'result');
        start.completeError(PlatformException(code: 'closed'));
        await tester.pump();
        expect(camera.results, isEmpty);
      },
    );

    for (final code in [
      'camera_unavailable',
      'camera_timeout',
      'camera_invalid_handle',
    ]) {
      platformTest('$platform routes async camera result $code', (
        tester,
      ) async {
        final camera = _CameraPlatform(tester, platform);
        await camera.mount();
        await tester.pump();
        expect(camera.results, isEmpty);
        final response = {'ok': false, 'error': code};
        final payload = Uint8List.fromList(utf8.encode(jsonEncode(response)));
        await camera.emit(payload, method: 'result');
        await tester.pump();
        expect(camera.results, [response]);
      });
    }

    platformTest('$platform reports a synthetic start exception', (
      tester,
    ) async {
      final start = Completer<void>();
      final camera = _CameraPlatform(tester, platform);
      await camera.mount(start: start.future);
      start.completeError(PlatformException(code: 'unavailable'));
      await tester.pump();
      expect(camera.results, [
        {'ok': false, 'error': 'camera_start_failed'},
      ]);
    });

    platformTest('$platform disposed view ignores a late first-frame event', (
      tester,
    ) async {
      final camera = _CameraPlatform(tester, platform);
      await camera.mount();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await camera.firstFrame();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(_coverKey), findsNothing);
      expect(camera.results, isEmpty);
      expect(camera.calls.where((c) => c.method == 'stop'), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }
}
