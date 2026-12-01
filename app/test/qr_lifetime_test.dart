import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';

void main() {
  test(
    'untimed is explicit and cannot be confused with expired or missing',
    () {
      final lifetime = QrLifetime.fromNative({'kind': 'untimed'});
      expect(lifetime, isA<UntimedQrLifetime>());
      expect(lifetime.remaining, isNull);
      expect(lifetime.toNative(), {'kind': 'untimed'});
      for (final value in [
        null,
        0,
        {},
        {'remainingMs': 0},
        {'kind': 'timed', 'remainingMs': 0},
        {'kind': 'untimed', 'remainingMs': 0},
        {'kind': 'timed', 'remainingMs': 300001},
      ]) {
        expect(() => QrLifetime.fromNative(value), throwsFormatException);
      }
    },
  );

  test('finite native budgets remain positive and bounded', () {
    final lifetime = QrLifetime.fromNative({
      'kind': 'timed',
      'remainingMs': 299999,
    });
    expect(lifetime, isA<TimedQrLifetime>());
    expect(lifetime.remaining, const Duration(milliseconds: 299999));
  });
}
