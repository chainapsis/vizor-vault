// A separate test-only Dart entrypoint for the macOS Metal renderer. All
// pointer events are local to this binding. No system input or capture APIs.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/desktop/device.dart';
import 'package:vizor_vault/desktop/main.dart' hide main;

final _screen = GlobalKey();
final _output = Directory(Platform.environment['VAULT_QR_TEST_ARTIFACTS']!);
int _pointer = 0;

class _OffscreenBinding extends DesktopBinding {
  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    super.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }
}

Future<void> _pump([int ms = 100]) async {
  await Future<void>.delayed(Duration(milliseconds: ms));
  SchedulerBinding.instance.scheduleFrame();
  await SchedulerBinding.instance.endOfFrame;
}

Future<void> _capture(String name) async {
  await _pump();
  final boundary =
      _screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 2);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(
      '${_output.path}/metal-$name.png',
    ).writeAsBytes(Uint8List.sublistView(data!));
  } finally {
    image.dispose();
  }
}

Future<Rect> _find(bool Function(Widget) select) async {
  Rect? hit;
  void visit(Element el) {
    if (hit != null) return;
    if (select(el.widget)) {
      final box = el.findRenderObject();
      if (box is RenderBox &&
          box.attached &&
          box.hasSize &&
          !box.size.isEmpty) {
        hit = box.localToGlobal(Offset.zero) & box.size;
      }
    }
    if (hit == null) el.visitChildren(visit);
  }

  for (var n = 0; n < 160; n++) {
    await _pump(50);
    visit(_screen.currentContext! as Element);
    if (hit != null) return hit!;
  }
  throw StateError('Expected control was not rendered.');
}

Future<Rect> _button(String id) =>
    _find((w) => w is Semantics && w.properties.identifier == id);

Future<void> _touch(Offset start, [Offset? end]) async {
  final binding = WidgetsBinding.instance;
  final id = ++_pointer;
  final time = Stopwatch()..start();
  binding.handlePointerEvent(
    PointerDownEvent(
      pointer: id,
      position: start,
      device: 3,
      timeStamp: time.elapsed,
    ),
  );
  await _pump(30);
  var position = start;
  if (end != null) {
    for (var n = 1; n <= 18; n++) {
      final next = Offset.lerp(start, end, n / 18)!;
      binding.handlePointerEvent(
        PointerMoveEvent(
          pointer: id,
          position: next,
          delta: next - position,
          device: 3,
          timeStamp: time.elapsed,
        ),
      );
      position = next;
      await _pump(19);
    }
  }
  binding.handlePointerEvent(
    PointerUpEvent(
      pointer: id,
      position: position,
      device: 3,
      timeStamp: time.elapsed,
    ),
  );
  await _pump(50);
}

Future<void> _pin() async {
  for (final digit in '012345'.split('')) {
    await _touch((await _find((w) => w is Text && w.data == digit)).center);
  }
}

Future<void> _run() async {
  await _find((w) => w is Text && w.data == '0');
  await _pump(650);
  await _capture('unlock');
  await _pin();
  await _button(VaultSemanticIds.actionScanRequest);
  await _pump(4000);
  await _capture('home');
  await _touch((await _button(VaultSemanticIds.actionScanRequest)).center);
  // The key only appears when the mobile 3D scene could be drawn.
  final viewport = await _button(VaultSemanticIds.homeUnlock);
  await _pump(1000);
  await _capture('key');
  await _touch(
    viewport.center + const Offset(0, 220),
    viewport.center - const Offset(0, 170),
  );
  await _find((w) => w is Texture);
  await _pump(580);
  await _capture('scan');
  await _pump(1700);
  await _capture('partial');
  await _find((w) => w is SlideToApprove && w.enabled);
  await _pump(950);
  await _capture('review');
  final track = await _find((w) => w is SlideToApprove && w.enabled);
  await _touch(
    track.centerLeft + const Offset(29, 0),
    track.centerRight - const Offset(15, 0),
  );
  await _find((w) => w is Text && w.data == '0');
  await _pump(650);
  await _capture('approval');
  await _pin();
  await _find((w) => w is CustomPaint && w.painter is QrMatrixPainter);
  await _pump(620);
  await _capture('response');
}

Future<void> main() async {
  _OffscreenBinding().handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  FlutterError.onError = (_) => exit(3);
  runApp(
    RepaintBoundary(
      key: _screen,
      child: Simulator(
        prepare: () => Device.prepare(
          executable: Platform.environment['VAULT_DEVICE_TEST_BINARY']!,
        ),
      ),
    ),
  );
  try {
    await _run().timeout(const Duration(seconds: 60));
    exit(0);
  } catch (_) {
    stderr.writeln('Offscreen mobile rendering failed.');
    exit(2);
  }
}
