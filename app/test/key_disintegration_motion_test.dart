import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/motion/key_disintegration_motion.dart';

void main() {
  test('grains are finite, neutral-sized and remain close to their origin', () {
    var visible = 0;
    for (var frame = 0; frame <= 100; frame++) {
      for (var i = 0; i < KeyDisintegrationMotion.samples.length; i++) {
        final grain = KeyDisintegrationMotion.grain(i, frame / 100);
        if (grain == null) continue;
        visible++;
        expect(grain.size, inExclusiveRange(0, 0.013));
        final distance = math.sqrt(
          grain.x * grain.x + grain.y * grain.y + grain.z * grain.z,
        );
        expect(distance, lessThan(KeyDisintegrationMotion.maxDrift));
      }
    }
    expect(visible, greaterThan(0));
    expect(KeyDisintegrationMotion.samples.length, lessThanOrEqualTo(24));
  });

  test('no grains survive completion or reappear when an effect resets', () {
    for (final progress in [-1.0, 0.0, 1.0, 2.0, 0.0]) {
      for (var i = 0; i < KeyDisintegrationMotion.samples.length; i++) {
        expect(KeyDisintegrationMotion.grain(i, progress), isNull);
      }
    }
    expect(
      KeyDisintegrationMotion.duration,
      lessThan(const Duration(milliseconds: 640)),
    );
  });
}
