import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/camera_service.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/ui/qr_camera.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/seal_screen.dart';

String handle(int generation) => List.filled(64, '$generation').join();
Map<String, dynamic> completed(String id) {
  final manifest = jsonDecode(
    File('../fixtures/ordinary-send/manifest.json').readAsStringSync(),
  );
  return {
    'ok': true,
    'handle': id,
    'review': jsonDecode(
      File('../fixtures/ordinary-send/review.json').readAsStringSync(),
    ),
    'reviewHash': manifest['review_hash'],
    'requestDigest': manifest['request_digest'],
    'effectHash': manifest['effect_hash'],
  };
}

class CameraStub implements CameraService {
  bool permitted = true;
  Completer<bool>? pending;
  @override
  Future<bool> requestPermission() async =>
      pending == null ? permitted : pending!.future;
}

class ScanNative implements NativeService {
  final calls = <Map<String, dynamic>>[];
  Completer<Map<String, dynamic>>? pending;
  int generation = 0;
  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(command);
    if (command['op'] == 'scanbegin') {
      generation++;
      return pending == null
          ? {'ok': true, 'handle': handle(generation), 'status': 'scanning'}
          : pending!.future;
    }
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async => {'physicalValidation': false};
}

SealController create(ScanNative native, CameraStub camera) => SealController(
  native,
  cameraService: camera,
  fixtureLoader: () async => {'account': 'aabb', 'request': 'ccdd'},
);

void main() {
  test('scan uses local account only and retains native handle through progress and review', () async {
    final native = ScanNative();
    final controller = create(native, CameraStub());
    addTearDown(controller.dispose);
    await controller.startScan();
    final id = controller.scanHandle!;
    expect(native.calls.last, {'op': 'scanbegin', 'account': 'aabb'});
    for (final status in ['incomplete', 'duplicate']) {
      controller.acceptCameraResult(id, {
        'ok': true,
        'handle': id,
        'status': status,
        'uniqueFragments': 2,
        'expectedFragments': 6,
      });
      expect(controller.uniqueFragments, 2);
    }
    await controller.loadRequest();
    await controller.startScan();
    expect(native.generation, 1);
    controller.acceptCameraResult(id, completed(id));
    expect(controller.scanHandle, isNull);
    expect(controller.review!.handle, id);
    controller.acceptCameraResult(id, {'ok': false});
    expect(controller.review!.handle, id);
  });
  test('denied camera creates no native session and permits retry', () async {
    final native = ScanNative();
    final camera = CameraStub()..permitted = false;
    final controller = create(native, camera);
    addTearDown(controller.dispose);
    await controller.startScan();
    expect(native.calls, isEmpty);
    expect(controller.error, contains('permission'));
    camera.permitted = true;
    await controller.startScan();
    expect(controller.scanHandle, isNotNull);
    expect(controller.error, isNull);
  });
  test(
    'permission result after background cannot start a native session',
    () async {
      final native = ScanNative();
      final camera = CameraStub()..pending = Completer<bool>();
      final controller = create(native, camera);
      addTearDown(controller.dispose);
      final opening = controller.startScan();
      await controller.cancel(background: true);
      camera.pending!.complete(true);
      await opening;
      expect(controller.covered, isTrue);
      expect(native.generation, 0);
      expect(controller.scanHandle, isNull);
    },
  );
  test(
    'first permission grant waits for active UI without requiring another tap',
    () async {
      final native = ScanNative();
      final camera = CameraStub()..pending = Completer<bool>();
      final controller = create(native, camera);
      addTearDown(controller.dispose);
      final opening = controller.startScan();
      controller.onLifecycle(AppLifecycleState.inactive);
      camera.pending!.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(native.generation, 0);
      expect(controller.covered, isTrue);
      controller.onLifecycle(AppLifecycleState.resumed);
      await opening;
      expect(native.generation, 1);
      expect(controller.scanHandle, isNotNull);
    },
  );

  test(
    'actual background during permission discards intent after resume',
    () async {
      final native = ScanNative();
      final camera = CameraStub()..pending = Completer<bool>();
      final controller = create(native, camera);
      addTearDown(controller.dispose);
      final opening = controller.startScan();
      controller.onLifecycle(AppLifecycleState.inactive);
      controller.onLifecycle(AppLifecycleState.paused);
      controller.onLifecycle(AppLifecycleState.resumed);
      camera.pending!.complete(true);
      await opening;
      expect(native.generation, 0);
      expect(controller.scanHandle, isNull);
    },
  );

  test('old camera callback cannot replace or clear a newer session', () async {
    final native = ScanNative();
    final controller = create(native, CameraStub());
    addTearDown(controller.dispose);
    await controller.startScan();
    final old = controller.scanHandle!;
    await controller.cancel();
    await controller.startScan();
    final current = controller.scanHandle!;
    controller.acceptCameraResult(old, completed(old));
    controller.acceptCameraResult(old, {'ok': false});
    expect(controller.scanHandle, current);
    expect(controller.review, isNull);
    controller.acceptCameraResult(current, completed(current));
    expect(controller.review!.handle, current);
  });
  test(
    'invalid matched progress and substituted handles discard scan',
    () async {
      final native = ScanNative();
      final controller = create(native, CameraStub());
      addTearDown(controller.dispose);
      for (final invalid in [
        {
          'handle': handle(9),
          'status': 'incomplete',
          'uniqueFragments': 1,
          'expectedFragments': 6,
        },
        {
          'status': 'incomplete',
          'uniqueFragments': 257,
          'expectedFragments': 6,
        },
        {
          'status': 'incomplete',
          'uniqueFragments': 1,
          'expectedFragments': 129,
        },
        {
          'status': 'host_verified',
          'uniqueFragments': 1,
          'expectedFragments': 6,
        },
      ]) {
        await controller.startScan();
        final id = controller.scanHandle!;
        controller.acceptCameraResult(id, {
          'ok': true,
          'handle': id,
          ...invalid,
        });
        await Future<void>.delayed(Duration.zero);
        expect(controller.scanHandle, isNull);
        expect(controller.review, isNull);
        expect(native.calls.last, {'op': 'reset'});
      }
    },
  );
  testWidgets('native begin latency does not extend the scan deadline', (
    tester,
  ) async {
    final native = ScanNative()..pending = Completer<Map<String, dynamic>>();
    final controller = create(native, CameraStub());
    addTearDown(controller.dispose);
    final opening = controller.startScan();
    await tester.pump();
    await tester.pump(const Duration(seconds: 120));
    native.pending!.complete({
      'ok': true,
      'handle': handle(1),
      'status': 'scanning',
    });
    await opening;
    expect(controller.scanHandle, isNull);
    expect(native.calls.last, {'op': 'cancel', 'handle': handle(1)});
  });
  testWidgets('scan completion does not extend the original deadline', (
    tester,
  ) async {
    final controller = create(ScanNative(), CameraStub());
    addTearDown(controller.dispose);
    final opening = controller.startScan();
    await tester.pump();
    await opening;
    final id = controller.scanHandle!;
    await tester.pump(const Duration(seconds: 119));
    controller.acceptCameraResult(id, completed(id));
    expect(controller.review, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.review, isNull);
  });
  test('camera result decoder accepts bounded typed JSON only', () {
    expect(
      decodeCameraResult(Uint8List.fromList(utf8.encode('{"ok":true}')))['ok'],
      isTrue,
    );
    for (final payload in [
      null,
      'payload',
      Uint8List(0),
      Uint8List(128 * 1024 + 1),
      Uint8List.fromList([255]),
      Uint8List.fromList(utf8.encode('[]')),
    ]) {
      expect(() => decodeCameraResult(payload), throwsFormatException);
    }
  });
  test('permission channel has no import payload', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformCameraService.channel, (
      call,
    ) async {
      expect(call.method, 'permission');
      expect(call.arguments, isNull);
      return false;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        PlatformCameraService.channel,
        null,
      ),
    );
    expect(await PlatformCameraService().requestPermission(), isFalse);
  });
  testWidgets('camera preview semantics are descriptive and payload-free', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: QrCameraPreviewSemantics(
          child: Semantics(
            label: 'secret request payload',
            child: const ColoredBox(color: Colors.black),
          ),
        ),
      ),
    );

    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('qr-camera-preview-semantics')),
      ),
      isSemantics(
        label: 'QR scanner camera preview',
        hint: 'Keep the full QR code inside the camera frame.',
        isImage: true,
      ),
    );
    expect(find.bySemanticsLabel('secret request payload'), findsNothing);
    semantics.dispose();
  });
  testWidgets(
    'narrow large-text scanner supports cancellation and background cover',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = create(ScanNative(), CameraStub());
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: SealScreen(
            controller: controller,
            cameraBuilder: (_, onResult) =>
                const ColoredBox(color: Colors.black),
          ),
        ),
      );
      await tester.tap(find.text('Scan QR request'));
      await tester.pump();
      await tester.pump();
      expect(controller.scanHandle, isNotNull);
      await tester.scrollUntilVisible(find.text('Cancel scan'), 300);
      await tester.drag(find.byType(ListView), const Offset(0, -160));
      await tester.pump();
      expect(find.text('Waiting for QR frames…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel scan'));
      await tester.pump();
      expect(controller.scanHandle, isNull);
      await controller.startScan();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Review hidden'), findsOneWidget);
      expect(controller.scanHandle, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    },
  );
}
