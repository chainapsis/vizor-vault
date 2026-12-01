import 'dart:math' as math;
import 'dart:ui';

/// Works out the camera that puts the closed padlock exactly into a given
/// on-screen rect (the empty slot in the home layout), so the 3D lock sits
/// where the design's illustration did on any phone.
///
/// The lock's depth is small next to its distance from the camera (about a
/// sixteenth), so the maths treats it as flat at the camera target.
class LockFraming {
  const LockFraming._(this.scale, this.distance, this.lookAtX, this.lookAtY);

  /// The closed lock's vertical extent in padlock.glb (bottom plate to
  /// shackle top), in the model's units, Y up.
  static const double lockBottom = -0.1975;
  static const double lockTop = 2.0251;

  /// Logical px per model unit at the lock.
  final double scale;

  /// Camera distance from the lock (model units) for the given field of view.
  final double distance;

  /// The point the camera looks at, in model space.
  final double lookAtX;
  final double lookAtY;

  factory LockFraming.solve({
    required Size viewport,
    required Rect slot,
    required double fovY,
  }) {
    final scale = slot.height / (lockTop - lockBottom);
    final visibleHeight = viewport.height / scale;
    final distance = (visibleHeight / 2) / math.tan(fovY / 2);
    // Screen y grows downwards, model y upwards.
    final lookAtY =
        (lockTop + lockBottom) / 2 +
        (slot.center.dy - viewport.height / 2) / scale;
    // flutter_scene's camera looks along +Z with world +X to the screen's right.
    final lookAtX = -(slot.center.dx - viewport.width / 2) / scale;
    return LockFraming._(scale, distance, lookAtX, lookAtY);
  }

  /// Where a model height lands on screen (logical px from the top).
  double screenY(double modelY, Size viewport) =>
      viewport.height / 2 - (modelY - lookAtY) * scale;
}
