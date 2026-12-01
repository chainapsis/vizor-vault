import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/widgets/lock_framing.dart';

void main() {
  const viewport = Size(402, 874);
  const fovY = 25 * 3.141592653589793 / 180;

  test('the closed lock lands exactly in the slot', () {
    final slot = Rect.fromLTWH(108, 214, 186, 260);
    final f = LockFraming.solve(viewport: viewport, slot: slot, fovY: fovY);
    expect(f.screenY(LockFraming.lockTop, viewport), closeTo(slot.top, 0.01));
    expect(
      f.screenY(LockFraming.lockBottom, viewport),
      closeTo(slot.bottom, 0.01),
    );
  });

  test('a horizontally centred slot needs no sideways shift', () {
    final slot = Rect.fromCenter(
      center: const Offset(201, 344),
      width: 186,
      height: 260,
    );
    final f = LockFraming.solve(viewport: viewport, slot: slot, fovY: fovY);
    expect(f.lookAtX, closeTo(0, 1e-9));
  });

  test('a slot right of centre shifts the camera so the lock moves right', () {
    final slot = Rect.fromCenter(
      center: const Offset(251, 344),
      width: 186,
      height: 260,
    );
    final f = LockFraming.solve(viewport: viewport, slot: slot, fovY: fovY);
    expect(f.lookAtX, lessThan(0));
  });

  test('a bigger slot means a closer camera', () {
    final small = LockFraming.solve(
      viewport: viewport,
      slot: Rect.fromCenter(
        center: const Offset(201, 344),
        width: 186,
        height: 200,
      ),
      fovY: fovY,
    );
    final big = LockFraming.solve(
      viewport: viewport,
      slot: Rect.fromCenter(
        center: const Offset(201, 344),
        width: 186,
        height: 300,
      ),
      fovY: fovY,
    );
    expect(big.distance, lessThan(small.distance));
    expect(big.scale, greaterThan(small.scale));
  });
}
