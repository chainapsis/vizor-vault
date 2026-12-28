import 'dart:math' as math;

/// Turns phone rotation (gyroscope rates) into a small camera orbit around
/// the padlock, like iOS wallpaper parallax: the lock behaves as if it sits
/// in space behind the screen, so turning the phone reveals a sliver of its
/// sides, and the view drifts back to centre while the phone is held still.
///
/// Phone axes (portrait): x points right, y points up the screen, z out of
/// the screen; rates follow the right-hand rule, as both iOS and Android
/// report them.
class TiltParallax {
  TiltParallax({
    this.maxYaw = 8 * math.pi / 180,
    this.maxPitch = 5 * math.pi / 180,
    this.gain = 0.6,
    this.recenterSeconds = 1.5,
    this.smoothingSeconds = 0.06,
  });

  /// Furthest the camera orbits left/right (radians).
  final double maxYaw;

  /// Furthest the camera orbits up/down (radians). Kept small so the top and
  /// bottom of the lock are only ever glimpsed, never shown fully.
  final double maxPitch;

  /// Camera orbit per radian of phone rotation.
  final double gain;

  /// How quickly the view drifts back to centre once the phone stops moving.
  final double recenterSeconds;

  /// Smooths sensor steps (50 Hz) into the render rate (60-120 Hz).
  final double smoothingSeconds;

  // Accumulated phone rotation about its x and y axes (radians). Leaks back
  // to zero, and is clamped so swinging past the limit doesn't wind up.
  double _turnX = 0;
  double _turnY = 0;

  double _yaw = 0;
  double _pitch = 0;

  /// Camera orbit around the vertical axis; positive moves the camera to
  /// the right, revealing the lock's right side.
  double get yaw => _yaw;

  /// Camera orbit up/down; positive raises the camera, revealing the top.
  double get pitch => _pitch;

  /// Camera-angle threshold (radians, ~0.03 deg / < 0.1 logical px) below
  /// which orbit deltas are sub-pixel and the 3D view can stop ticking.
  static const double settleEpsilon = 0.0005;

  /// Gyroscope noise floor (rad/s, ~0.86 deg/s) ignored while at rest so
  /// stationary MEMS sensor jitter does not wake the 3D render loop.
  static const double wakeRateThreshold = 0.015;

  /// Whether [tick] still needs to move the smoothed camera toward its target.
  bool get hasPendingMotion =>
      (gain * _turnY - _yaw).abs() >= settleEpsilon ||
      (-gain * _turnX - _pitch).abs() >= settleEpsilon;

  /// Whether both the smoothed camera orbit and target orbit are centred.
  bool get isAtRest =>
      _yaw.abs() < settleEpsilon &&
      _pitch.abs() < settleEpsilon &&
      (gain * _turnY).abs() < settleEpsilon &&
      (gain * _turnX).abs() < settleEpsilon;

  /// Feeds one gyroscope sample: rotation rates in rad/s and the time since
  /// the previous sample in seconds.
  void addRotationRate({
    required double x,
    required double y,
    required double dt,
  }) {
    final belowWakeRate =
        x.abs() < wakeRateThreshold && y.abs() < wakeRateThreshold;
    if (belowWakeRate && isAtRest) {
      reset();
      return;
    }
    final step = dt.clamp(0.0, _maxStep);
    final leak = math.exp(-step / recenterSeconds);
    _turnX = ((_turnX + x * step) * leak).clamp(
      -maxPitch / gain,
      maxPitch / gain,
    );
    _turnY = ((_turnY + y * step) * leak).clamp(-maxYaw / gain, maxYaw / gain);
    if (belowWakeRate && isAtRest) {
      reset();
    }
  }

  /// Advances the smoothed output by one rendered frame of [dt] seconds.
  void tick(double dt) {
    final k = 1 - math.exp(-dt.clamp(0.0, _maxStep) / smoothingSeconds);
    // Right edge away from you (+y) reveals the right side; top edge towards
    // you (+x) means looking up at the lock, so the camera drops.
    _yaw += (gain * _turnY - _yaw) * k;
    _pitch += (-gain * _turnX - _pitch) * k;
    if (isAtRest) {
      reset();
    }
  }

  void reset() {
    _turnX = 0;
    _turnY = 0;
    _yaw = 0;
    _pitch = 0;
  }

  /// Longest step trusted in one go (a resumed app can report seconds).
  static const double _maxStep = 0.1;
}
