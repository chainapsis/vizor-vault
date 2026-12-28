import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';

import 'pixel_comparison.dart';
import 'qr_painter_baseline.dart';

Future<Uint8List> raster(ui.PictureRecorder recorder, int pixels) async {
  final picture = recorder.endRecording();
  final image = await picture.toImage(pixels, pixels);
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final bytes = Uint8List.fromList(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
  image.dispose();
  picture.dispose();
  return bytes;
}

void checkQrPainter(int modules) {
  TestWidgetsFlutterBinding.ensureInitialized();
  QrFrame frameForTest() {
    if (modules == 85) {
      // Frozen public matrix, only used for pixel comparisons.
      return QrFrame.fromNativeBytes(
        modules,
        File('test/support/public_qr_fixture.bin').readAsBytesSync(),
      );
    }
    final packed = Uint8List(QrFrame.byteLength(modules));
    for (var i = 0; i < modules * modules; ++i) {
      if ((i * 13 + i ~/ modules) % 11 < 6) packed[i >> 3] |= 0x80 >> (i & 7);
    }
    return QrFrame.fromNativeBytes(modules, packed);
  }

  // Keep all pixel comparisons, with each logical size under its own timeout.
  for (final side in [200.0, 272.0, 318.0, 319.5, 320.0, 375.0, 375.25]) {
    test(
      'horizontal runs preserve every pixel of $modules-module matrices at $side logical pixels',
      () async {
        final frame = frameForTest();
        addTearDown(frame.close);
        for (final quiet in [0.0, 12.0, 20.0, 28.0]) {
          for (final dpr in [1.0, 2.0, 2.625, 2.75, 3.0]) {
            final a = ui.PictureRecorder();
            final b = ui.PictureRecorder();
            final ca = ui.Canvas(a)..scale(dpr);
            final cb = ui.Canvas(b)..scale(dpr);
            BaselineQrMatrixPainter(
              frame,
              quietZoneOutside: quiet,
            ).paint(ca, ui.Size.square(side));
            QrMatrixPainter(
              frame,
              quietZoneOutside: quiet,
            ).paint(cb, ui.Size.square(side));
            expectSamePixels(
              await raster(b, (side * dpr).round()),
              await raster(a, (side * dpr).round()),
              reason: 'modules=$modules side=$side quiet=$quiet dpr=$dpr',
            );
          }
        }
      },
    );
  }
  test('closed $modules-module frames preserve every pixel', () async {
    final frame = frameForTest()..close();
    final a = ui.PictureRecorder();
    final b = ui.PictureRecorder();
    BaselineQrMatrixPainter(frame)
        .paint(ui.Canvas(a), const ui.Size.square(200));
    QrMatrixPainter(frame).paint(ui.Canvas(b), const ui.Size.square(200));
    expectSamePixels(
      await raster(b, 200),
      await raster(a, 200),
      reason: 'closed frame',
    );
  });
}
