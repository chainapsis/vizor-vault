import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/motion/tilt_parallax.dart';

/// Feeds a constant rotation rate for [seconds] at 50 Hz, then lets the
/// smoothing catch up.
void rotate(
  TiltParallax p, {
  double x = 0,
  double y = 0,
  required double seconds,
}) {
  const dt = 0.02;
  for (var t = 0.0; t < seconds; t += dt) {
    p.addRotationRate(x: x, y: y, dt: dt);
    p.tick(dt);
  }
}

void main() {
  const deg = math.pi / 180;

  test('starts centred', () {
    final p = TiltParallax();
    expect(p.yaw, 0);
    expect(p.pitch, 0);
  });

  test('turning the right edge away orbits the camera to the right', () {
    final p = TiltParallax();
    rotate(p, y: 0.5, seconds: 0.2); // ~5.7° of phone rotation
    expect(p.yaw, greaterThan(0));
    expect(p.pitch, 0);
  });

  test('tipping the top edge towards you orbits the camera down', () {
    final p = TiltParallax();
    rotate(p, x: 0.5, seconds: 0.2);
    expect(p.pitch, lessThan(0));
    expect(p.yaw, 0);
  });

  test('never orbits past the limits, however far the phone turns', () {
    final p = TiltParallax();
    rotate(p, x: -3, y: 3, seconds: 1);
    expect(p.yaw, closeTo(p.maxYaw, 1e-6));
    expect(p.pitch, closeTo(p.maxPitch, 1e-6));
    expect(p.maxYaw, lessThanOrEqualTo(10 * deg));
    expect(p.maxPitch, lessThanOrEqualTo(6 * deg));
  });

  test('drifts back to centre once the phone is held still', () {
    final p = TiltParallax();
    rotate(p, y: 1, seconds: 0.2);
    final tilted = p.yaw;
    rotate(p, seconds: 4);
    expect(p.yaw.abs(), lessThan(tilted * 0.1));
  });

  test('responds straight away when turned back after hitting the limit', () {
    final p = TiltParallax();
    rotate(p, y: 4, seconds: 1); // far past the limit
    rotate(p, y: -1, seconds: 0.15);
    expect(p.yaw, lessThan(p.maxYaw * 0.8));
  });

  test('a long gap between samples (app resumed) does not jump', () {
    final p = TiltParallax();
    p.addRotationRate(x: 0, y: 1, dt: 5);
    p.tick(0.02);
    expect(p.yaw.abs(), lessThan(p.maxYaw));
  });

  test('reset snaps back to centre', () {
    final p = TiltParallax();
    rotate(p, x: 1, y: 1, seconds: 0.3);
    p.reset();
    expect(p.yaw, 0);
    expect(p.pitch, 0);
  });

  test('stationary MEMS noise below wakeRateThreshold stays asleep at 0', () {
    final p = TiltParallax();
    const dt = 0.02;
    for (var i = 0; i < 250; i++) {
      p.addRotationRate(
        x: i.isEven ? 0.006 : -0.004,
        y: i.isEven ? -0.008 : 0.005,
        dt: dt,
      );
      expect(p.isAtRest, isTrue);
      expect(p.hasPendingMotion, isFalse);
      expect(p.yaw, 0);
      expect(p.pitch, 0);
    }
  });

  test('real rotation wakes immediately and settles cleanly back to rest', () {
    final p = TiltParallax();
    p.addRotationRate(x: 0, y: 0.5, dt: 0.02);
    expect(p.isAtRest, isFalse);
    expect(p.hasPendingMotion, isTrue);
    rotate(p, y: 0.5, seconds: 0.2);
    expect(p.yaw, greaterThan(TiltParallax.settleEpsilon));
    rotate(p, seconds: 10);
    expect(p.isAtRest, isTrue);
    expect(p.hasPendingMotion, isFalse);
    expect(p.yaw, 0);
    expect(p.pitch, 0);
  });
}
