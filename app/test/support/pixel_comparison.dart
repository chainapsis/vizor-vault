import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// Requires two raw RGBA images to be equal in every byte.
///
/// `expect(actual, expected)` reaches the same verdict, but its list matcher makes
/// several calls for each of up to five million bytes. This reads whole pixels.
void expectSamePixels(
  Uint8List actual,
  Uint8List expected, {
  required String reason,
}) {
  expect(actual.length, expected.length, reason: reason);
  final a = Uint32List.sublistView(actual);
  final b = Uint32List.sublistView(expected);
  for (var i = 0; i < a.length; i++) {
    if (a[i] == b[i]) continue;
    final at = i * 4;
    fail(
      '$reason: pixel $i is ${actual.sublist(at, at + 4)}, '
      'not ${expected.sublist(at, at + 4)}',
    );
  }
}
