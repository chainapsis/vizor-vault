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

  test('later native samples cannot renew a captured deadline', () {
    final original = QrPresentationBudget.capture(
      const TimedQrLifetime(Duration(seconds: 120)),
      now: const Duration(seconds: 10),
    );
    final later = original.tighten(
      const TimedQrLifetime(Duration(seconds: 120)),
      now: const Duration(seconds: 30),
    )!;
    expect(later.deadline, const Duration(seconds: 130));
    expect(
      later.remainingAt(const Duration(seconds: 30)),
      const Duration(seconds: 100),
    );

    final tightened = later.tighten(
      const TimedQrLifetime(Duration(seconds: 20)),
      now: const Duration(seconds: 40),
    )!;
    expect(tightened.deadline, const Duration(seconds: 60));
    expect(tightened.isLive(const Duration(seconds: 60)), isFalse);
    expect(tightened.remainingAt(const Duration(seconds: 90)), Duration.zero);
    expect(
      tightened
          .tighten(
            const TimedQrLifetime(Duration(seconds: 120)),
            now: const Duration(seconds: 90),
          )!
          .isLive(const Duration(seconds: 90)),
      isFalse,
    );
  });

  test('untimed stays distinct from a missing or expired presentation', () {
    final untimed = QrPresentationBudget.capture(
      const UntimedQrLifetime(),
      now: Duration.zero,
    );
    final timed = QrPresentationBudget.capture(
      const TimedQrLifetime(Duration(seconds: 1)),
      now: Duration.zero,
    );
    expect(untimed.isLive(const Duration(days: 1)), isTrue);
    expect(untimed.remainingAt(const Duration(days: 1)), isNull);
    expect(timed.isLive(const Duration(seconds: 1)), isFalse);
    expect(untimed.constrainedBy(timed), isNull);
    expect(timed.constrainedBy(untimed), isNull);
  });

  test('a reply kept under a privacy cover retains its original deadline', () {
    final budget = QrPresentationBudget.capture(
      const TimedQrLifetime(Duration(seconds: 90)),
      now: const Duration(seconds: 100),
      capturedDeadline: const Duration(seconds: 80),
    );
    expect(budget.deadline, const Duration(seconds: 80));
    expect(budget.isLive(const Duration(seconds: 100)), isFalse);
    expect(budget.remainingAt(const Duration(seconds: 100)), Duration.zero);
  });
}
