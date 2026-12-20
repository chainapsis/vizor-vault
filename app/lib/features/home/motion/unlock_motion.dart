import 'dart:math' as math;

import 'package:flutter/animation.dart';

import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import 'key_disintegration_motion.dart';

/// Where each moving part of the padlock sits for a given point in the
/// unlock interaction. Distances are in model units (metres, as exported
/// from Blender), angles in radians.
class UnlockPose {
  const UnlockPose({
    required this.keyLift,
    required this.keyTurn,
    required this.shackleLift,
  });

  /// How far the key has travelled up into the keyway.
  final double keyLift;

  /// How far the key has turned around its blade.
  final double keyTurn;

  /// How far the shackle has popped up out of the body.
  final double shackleLift;
}

/// The unlock choreography, kept free of rendering so it can be tested.
///
/// The interaction has two stages:
/// * `insert` (0..1) follows the user's finger: the key slides up into the
///   lock.
/// * `unlock` (0..1) plays by itself once the key is seated: the key turns,
///   then the shackle pops open.
abstract final class UnlockMotion {
  // Distances are in padlock.glb's own units (Y up), measured from the
  // export: key collar (where the blade meets the bow) at y -1.035, plug
  // bottom at -0.236, key tip at -0.471, bow bottom at -1.805.

  /// Travel from the key's exported position until its collar meets the
  /// plug.
  static const double exportedSeatDistance = 0.799;

  /// How far below its exported position the key rests. The export leaves
  /// 0.235 between key tip and lock (about a tenth of the lock's height);
  /// this makes it about a quarter, the gap chosen for the earlier model.
  static const double keyStartDrop = 0.314;

  /// Total key travel from its resting position until it's seated.
  static const double keyInsertDistance = exportedSeatDistance + keyStartDrop;

  /// Bottom of the key's bow at rest, model Y.
  static const double keyRestBottom = -1.805 - keyStartDrop;

  /// The key's length, tip to bow, measured on screen against the lock
  /// (172pt where the lock is 286pt tall).
  static const double keyLength = 1.336;

  /// Where the resting key's tip is.
  static const double keyRestTop = keyRestBottom + keyLength;

  /// How far the key turns. A real key turns 90°, but past ~45° the key
  /// goes edge-on to the camera and visually disappears, so keep it subtle.
  static const double keyTurnAngle = 30 * math.pi / 180;

  /// How far the shackle lifts. The short leg sits 0.27 inside the body, so
  /// this leaves a clear gap above it while the long leg stays 0.2 inside.
  static const double shackleLiftDistance = 0.45;

  /// Release past this much insertion and the key seats itself.
  static const double completeThreshold = 0.6;

  /// An upward fling faster than this (logical px/s) seats the key from
  /// anywhere; a downward one this fast always cancels.
  static const double flingVelocity = 800;

  /// How long the key turn + shackle pop takes once the key is seated.
  static const Duration unlockDuration = Duration(milliseconds: 900);

  /// The point in the unlock (0..1) where the shackle starts to move. The
  /// "hard" haptic fires here.
  static const double shackleReleasePoint = 0.4;

  // The turn is on-screen movement: a strong ease-in-out gives the key the
  // resistance-then-give of a real lock (Flutter's stock easeInOut is mushy).
  static const Curve _keyTurnCurve = Interval(
    0.0,
    0.45,
    curve: VaultMotion.easeInOut,
  );
  static const Curve _shackleCurve = Interval(
    shackleReleasePoint,
    1.0,
    curve: Curves.easeOutBack,
  );

  /// The beat between the shackle settling open and the camera screen
  /// fading up, so the unlock lands before the next thing starts.
  static const Duration scanDelay = Duration(milliseconds: 350);

  /// The fade from the open vault into the (black) camera screen.
  static const Duration scanTransition = Duration(milliseconds: 450);

  /// Where the loud clunk sits inside unlock1.flac (its envelope peaks at
  /// ~200 ms). Start the sound this much before the shackle pops.
  static const Duration soundPeakOffset = Duration(milliseconds: 200);

  /// The point in the unlock (0..1) to start the sound, so its clunk lands
  /// on the shackle pop.
  static double get soundCuePoint => math.max(
    0.0,
    shackleReleasePoint -
        soundPeakOffset.inMicroseconds / unlockDuration.inMicroseconds,
  );

  /// The "Slide up to unlock Vizor Vault" hint is fully shown at rest and gone once
  /// the key has moved this far in.
  static const double hintFadeOutBy = 0.15;

  static double hintOpacity(double insert) =>
      (1 - insert / hintFadeOutBy).clamp(0.0, 1.0);

  static UnlockPose pose({required double insert, required double unlock}) {
    final i = insert.clamp(0.0, 1.0);
    final u = unlock.clamp(0.0, 1.0);
    return UnlockPose(
      keyLift: i * keyInsertDistance,
      keyTurn: _keyTurnCurve.transform(u) * keyTurnAngle,
      shackleLift: _shackleCurve.transform(u) * shackleLiftDistance,
    );
  }

  /// Dissolve the seated key while closing the lock. Home returns on its
  /// existing timeline; only the hidden key resets its insertion position.
  static Future<void> relock({
    required AnimationController unlock,
    required AnimationController insert,
    required AnimationController present,
    required AnimationController keyExit,
    required Duration duration,
    required bool Function() isCurrent,
  }) async {
    try {
      await Future.wait([
        keyExit
            .animateTo(1, duration: KeyDisintegrationMotion.duration)
            .orCancel
            .then((_) {
              if (isCurrent()) insert.value = 0;
            }),
        (() async {
          await unlock.animateBack(0, duration: duration).orCancel;
          if (!isCurrent()) return;
          await present
              .animateBack(0, duration: duration, curve: VaultMotion.easeOut)
              .orCancel;
        })(),
      ]);
    } on TickerCanceled {
      // Visibility retirement and a new gesture own the replacement pose.
    }
  }

  static void restoreKey({
    required AnimationController insert,
    required AnimationController keyExit,
  }) {
    keyExit.stop();
    if (keyExit.isCompleted) insert.value = 0;
    keyExit.value = 0;
  }

  /// Immediate retirement for reduced motion and lost visibility.
  static void retire({
    required AnimationController unlock,
    required AnimationController insert,
    required AnimationController present,
    required AnimationController keyExit,
  }) {
    unlock.stop();
    insert.stop();
    present.stop();
    keyExit.stop();
    keyExit.value = 1;
    unlock.value = 0;
    insert.value = 0;
    present.value = 0;
  }

  /// Whether letting go should seat the key (true) or drop it back (false).
  /// [upwardVelocity] is in logical px/s, positive when moving up the screen.
  static bool shouldCompleteInsertion({
    required double progress,
    required double upwardVelocity,
  }) {
    if (upwardVelocity <= -flingVelocity) return false;
    if (upwardVelocity >= flingVelocity) return true;
    return progress >= completeThreshold;
  }
}
