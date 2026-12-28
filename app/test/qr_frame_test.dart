import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';

void main() {
  test(
    'MSB-first matrices preserve every module and close wipes the owned bytes',
    () {
      for (var size = 21; size <= 117; size += 4) {
        final packed = Uint8List((size * size + 7) >> 3);
        for (var i = 0; i < size * size; i += 3) {
          packed[i ~/ 8] |= 1 << (7 - i % 8);
        }
        final frame = QrFrame.fromNativeBytes(size, packed);
        for (var i = 0; i < size * size; ++i) {
          expect(frame.isDark(i % size, i ~/ size), i % 3 == 0);
        }
        frame.close();
        expect(frame.isClosed, isTrue);
        expect(frame.isDark(0, 0), isFalse);
        expect(packed.every((v) => v == 0), isTrue);
      }
    },
  );

  test(
    'invalid sides, lengths and padding erase the entire working buffer',
    () {
      final length = QrFrame.byteLength(21);
      for (final (size, count) in [
        (20, length),
        (22, length),
        (121, length),
        (21.0, length),
        (21, length - 1),
        (21, length + 1),
        (21, length),
      ]) {
        final packed = Uint8List(count)..fillRange(0, count, 255);
        expect(
          () => QrFrame.fromNativeBytes(size, packed),
          throwsA(isA<NativeFailure>()),
        );
        expect(packed.every((v) => v == 0), isTrue);
      }
    },
  );
}
