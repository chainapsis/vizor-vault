import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';

void main() {
  test(
    'string modules retain their exact positions at every admitted side',
    () {
      for (var size = 21; size <= 117; size += 4) {
        final bits = List.generate(
          size * size,
          (i) => i % 3 == 0 ? '1' : '0',
        ).join();
        final frame = QrFrame.fromNative({'size': size, 'modules': bits});
        for (var y = 0; y < size; y++) {
          for (var x = 0; x < size; x++) {
            expect(frame.isDark(x, y), bits.codeUnitAt(y * size + x) == 49);
          }
        }
        frame.close();
        expect(frame.isClosed, isTrue);
        for (var y = 0; y < size; y++) {
          for (var x = 0; x < size; x++) {
            expect(frame.isDark(x, y), isFalse);
          }
        }
      }
    },
  );
  test(
    'invalid string units are refused at the first, middle and last position',
    () {
      for (final invalid in ['2', '/', 'a', '\u0100']) {
        for (final index in [0, 220, 440]) {
          final bits = '0' * 441;
          final input = bits.replaceRange(index, index + 1, invalid);
          expect(
            () => QrFrame.fromNative({'size': 21, 'modules': input}),
            throwsA(
              isA<NativeFailure>().having(
                (e) => e.code,
                'code',
                'invalid_qr_frame',
              ),
            ),
          );
        }
      }
    },
  );
  test(
    'the string path retains its exact map, side and length restrictions',
    () {
      final valid = {'size': 21, 'modules': '0' * 441};
      for (final value in [
        null,
        [],
        {'size': 21},
        {...valid, 'extra': 0},
        {...valid, 'size': 20},
        {...valid, 'size': 22},
        {...valid, 'size': 121},
        {...valid, 'size': 21.0},
        {...valid, 'modules': '0' * 440},
        {...valid, 'modules': '0' * 442},
        {...valid, 'modules': List.filled(441, 0)},
      ]) {
        expect(() => QrFrame.fromNative(value), throwsA(isA<NativeFailure>()));
      }
    },
  );
}
