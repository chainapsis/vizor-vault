import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';

Future<List<int>> _pixels(IconData icon) async {
  final painter = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontFamily: icon.fontFamily,
        fontSize: 28,
        color: const Color(0xff000000),
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final recorder = ui.PictureRecorder();
  painter.paint(ui.Canvas(recorder), const Offset(8, 8));
  painter.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(48, 48);
  picture.dispose();
  try {
    final bytes = (await image.toByteData())!;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
  }
}

void main() {
  testWidgets(
    'Material Symbols paint distinct ink instead of a missing glyph',
    (tester) async {
      await tester.runAsync(() async {
        const missing = IconData(
          0x10ffff,
          fontFamily: 'MaterialSymbolsRounded',
        );
        final tofu = await _pixels(missing);
        final known = <List<int>>[];
        for (final icon in [
          VaultIcons.back,
          VaultIcons.shield,
          VaultIcons.warnLine,
          VaultIcons.infoI,
          VaultIcons.alert,
          VaultIcons.close,
        ]) {
          final pixels = await _pixels(icon);
          expect(pixels, contains(isNonZero), reason: 'Glyph must paint ink');
          expect(pixels, isNot(orderedEquals(tofu)));
          for (final previous in known) {
            expect(pixels, isNot(orderedEquals(previous)));
          }
          known.add(pixels);
        }
      });
    },
  );
}
