import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'support/pixel_comparison.dart';

void main() {
  test('equal images pass and one changed byte anywhere fails', () {
    final image = Uint8List.fromList(List.generate(64, (i) => i * 3));
    expectSamePixels(Uint8List.fromList(image), image, reason: 'same');
    for (var i = 0; i < image.length; i++) {
      final changed = Uint8List.fromList(image)..[i] ^= 1;
      expect(
        () => expectSamePixels(changed, image, reason: 'byte $i'),
        throwsA(
          isA<TestFailure>().having(
            (failure) => failure.message,
            'message',
            contains('byte $i: pixel ${i ~/ 4} '),
          ),
        ),
      );
    }
    expect(
      () => expectSamePixels(image.sublist(4), image, reason: 'shorter'),
      throwsA(isA<TestFailure>()),
    );
  });
}
