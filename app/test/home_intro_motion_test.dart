import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/motion/home_motion.dart';

/// The first home's timeline: the lock turns in and swells, hangs, drops
/// and lands, then a ring runs out and home appears behind it.
void main() {
  Duration ms(int value) => Duration(milliseconds: value);

  test(
    'the turn is as before: from about 34 degrees round to facing, over 2.6 s',
    () {
      expect(HomeIntroMotion.yawAt(Duration.zero), HomeIntroMotion.yaw);
      expect(HomeIntroMotion.yaw, moreOrLessEquals(0.6));
      expect(HomeIntroMotion.turn, ms(2600));
      expect(HomeIntroMotion.yawAt(HomeIntroMotion.turn), 0);
      // Always coming round, never back.
      var last = HomeIntroMotion.yawAt(Duration.zero);
      for (var t = 100; t <= 2600; t += 100) {
        final now = HomeIntroMotion.yawAt(ms(t));
        expect(now, lessThanOrEqualTo(last));
        last = now;
      }
    },
  );

  test('it swells while it turns, past its size, and hangs there', () {
    expect(HomeIntroMotion.scaleAt(Duration.zero), HomeIntroMotion.scaleFrom);
    expect(HomeIntroMotion.scaleFrom, lessThan(1));
    // Growing all through the swell, with the turn's ease.
    var last = HomeIntroMotion.scaleAt(Duration.zero);
    for (var t = 100; t <= HomeIntroMotion.swell.inMilliseconds; t += 100) {
      final now = HomeIntroMotion.scaleAt(ms(t));
      expect(now, greaterThan(last));
      last = now;
    }
    expect(
      HomeIntroMotion.scaleAt(HomeIntroMotion.swell),
      HomeIntroMotion.scalePeak,
    );
    expect(HomeIntroMotion.scalePeak, greaterThan(1.1));
    // The hang: still, at its largest, while the turn finishes.
    for (
      var t = HomeIntroMotion.swell.inMilliseconds;
      t < HomeIntroMotion.hang.inMilliseconds;
      t += 100
    ) {
      expect(HomeIntroMotion.scaleAt(ms(t)), HomeIntroMotion.scalePeak);
    }
    expect(
      HomeIntroMotion.hang - HomeIntroMotion.swell,
      greaterThanOrEqualTo(ms(300)),
    );
  });

  test('then it drops, gathering speed, and lands at its size as the turn finishes', () {
    // The swell, hang and drop together take three quarters of the turn.
    expect(HomeIntroMotion.land, ms(1920));
    final steps = [
      for (
        var t = HomeIntroMotion.hang.inMilliseconds;
        t <= HomeIntroMotion.land.inMilliseconds;
        t += 60
      )
        HomeIntroMotion.scaleAt(ms(t)),
    ];
    for (var i = 1; i < steps.length; i++) {
      expect(steps[i], lessThan(steps[i - 1]));
    }
    // Faster at the end than at the start: it is let go, not lowered.
    final first = steps[0] - steps[1];
    final lastStep = steps[steps.length - 2] - steps.last;
    expect(lastStep, greaterThan(first * 3));
    expect(
      HomeIntroMotion.scaleAt(HomeIntroMotion.land),
      moreOrLessEquals(1, epsilon: 1e-9),
    );
    // It lands with the turn all but done: under a degree left to come.
    expect(
      HomeIntroMotion.yawAt(HomeIntroMotion.land),
      lessThan(math.pi / 180),
    );
  });

  test('on landing it gives a little and comes back to its size', () {
    final after = [
      for (var t = 0; t <= HomeIntroMotion.settle.inMilliseconds; t += 20)
        HomeIntroMotion.scaleAt(HomeIntroMotion.land + ms(t)),
    ];
    final least = after.reduce((a, b) => a < b ? a : b);
    expect(least, lessThan(1));
    expect(least, greaterThan(1 - HomeIntroMotion.give - 1e-9));
    expect(
      HomeIntroMotion.scaleAt(HomeIntroMotion.land + HomeIntroMotion.settle),
      moreOrLessEquals(1, epsilon: 1e-9),
    );
    expect(
      HomeIntroMotion.scaleAt(HomeIntroMotion.total),
      moreOrLessEquals(1, epsilon: 1e-9),
    );
  });

  test('the ring starts as it lands, runs fast and slows, and is gone before the end', () {
    expect(HomeIntroMotion.waveAt(HomeIntroMotion.land - ms(1)), isNull);
    expect(HomeIntroMotion.waveAt(HomeIntroMotion.land), 0);
    // Half the way in well under half the time.
    expect(
      HomeIntroMotion.waveAt(HomeIntroMotion.land + ms(180))!,
      greaterThan(0.5),
    );
    expect(
      HomeIntroMotion.waveAt(HomeIntroMotion.land + HomeIntroMotion.wave),
      1,
    );
    expect(
      HomeIntroMotion.land + HomeIntroMotion.wave,
      lessThanOrEqualTo(HomeIntroMotion.total),
    );
  });

  test('home appears as the ring reaches it, and is settled by the end', () {
    expect(HomeIntroMotion.uiDelays, hasLength(3));
    for (final delay in HomeIntroMotion.uiDelays) {
      expect(delay, greaterThanOrEqualTo(HomeIntroMotion.land));
      expect(
        delay + HomeIntroMotion.uiLength,
        lessThanOrEqualTo(HomeIntroMotion.total),
      );
    }
    // The wallet and Scan request sit nearer the lock than the shortcuts.
    expect(
      HomeIntroMotion.uiDelays.last,
      greaterThan(HomeIntroMotion.uiDelays.first),
    );
  });
}
