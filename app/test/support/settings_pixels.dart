import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<Uint8List> settingsPixels(
  WidgetTester tester,
  GlobalKey boundary,
) async => (await tester.runAsync(() async {
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await render.toImage();
  try {
    return (await image.toByteData())!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}))!;

// Only the switch may dim. Keep every surrounding pixel and committed value.
Future<void> expectPendingSwitch(
  WidgetTester tester,
  GlobalKey boundary,
  Finder row,
  Uint8List idle, {
  required bool committed,
}) async {
  final switchControl = find.descendant(of: row, matching: find.byType(Switch));
  final box = tester
      .getRect(switchControl)
      .shift(-tester.getTopLeft(find.byKey(boundary)))
      .inflate(1);
  final width = tester.getSize(find.byKey(boundary)).width.ceil();
  final pending = await settingsPixels(tester, boundary);
  expect(pending.length, idle.length);
  var changed = false;
  for (var i = 0; i < pending.length; i++) {
    if (pending[i] == idle[i]) continue;
    changed = true;
    final pixel = i ~/ 4;
    if (!box.contains(
      Offset((pixel % width).toDouble(), (pixel ~/ width).toDouble()),
    )) {
      fail(
        'Pending toggle changed a pixel outside its control $box at ${pixel % width},${pixel ~/ width}',
      );
    }
  }
  expect(changed, isTrue);
  expect(tester.widget<Switch>(switchControl).value, committed);
}
