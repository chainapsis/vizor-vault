import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart' show VaultMotion;

/// Motion pieces the home padlock brings over from the padlock prototype.
abstract final class HomeMotion {
  /// iOS-like sheet curve: the key rising in.
  static const Curve drawer = Cubic(0.32, 0.72, 0, 1);

  /// Page-level fades.
  static const Duration page = Duration(milliseconds: 320);

  /// Exits are quicker than entrances.
  static const Duration pageExit = Duration(milliseconds: 200);

  /// Gap between staggered items entering together.
  static const Duration stagger = Duration(milliseconds: 50);
}

/// Fades a child in with a small upward settle, on a shared [animation]
/// starting at [delay] into it. Use one controller for a group and step the
/// delay to cascade items. With Reduce Motion on, only the fade stays.
class EntranceFade extends StatelessWidget {
  const EntranceFade({
    super.key,
    required this.animation,
    required this.child,
    this.delay = Duration.zero,
    this.total = const Duration(milliseconds: 600),
    this.length = const Duration(milliseconds: 400),
    this.offsetY = 8,
  });

  /// Runs 0 → 1 over [total].
  final Animation<double> animation;
  final Widget child;
  final Duration delay;
  final Duration total;

  /// How long this item's own fade takes.
  final Duration length;

  /// Logical px the item rises while fading in.
  final double offsetY;

  @override
  Widget build(BuildContext context) {
    final start = delay.inMicroseconds / total.inMicroseconds;
    final end = (delay + length).inMicroseconds / total.inMicroseconds;
    final t = animation.drive(
      CurveTween(
        curve: Interval(
          start.clamp(0.0, 1.0),
          end.clamp(0.0, 1.0),
          curve: VaultMotion.easeOut,
        ),
      ),
    );
    final still = VaultMotion.reduced(context);
    return FadeTransition(
      opacity: t,
      child: AnimatedBuilder(
        animation: t,
        child: child,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, still ? 0 : (1 - t.value) * offsetY),
          child: child,
        ),
      ),
    );
  }
}

/// The first home after setup, as one timeline counted from the moment the
/// lock appears. Seen once, so it can take its time.
///
///  1. The lock fades in turned away and comes round to face the person
///     ([yawAt]), and swells as it turns ([scaleAt]).
///  2. It hangs there, larger than life, for a beat.
///  3. It drops into its place, gathering speed, and lands ([land]): felt as
///     a thud.
///  4. From where it landed a ring runs out across the screen ([waveAt]),
///     and home appears behind it.
abstract final class HomeIntroMotion {
  // ---- The turn --------------------------------------------------------------

  /// From this far round (about 34°) to facing the person, slowing all the
  /// way.
  static const double yaw = 0.6;
  static const Duration turn = Duration(milliseconds: 2600);
  static const Curve turnCurve = Cubic(0.33, 1, 0.68, 1);

  /// The lock fading in, while it turns.
  static const Duration fade = Duration(milliseconds: 1000);

  // ---- The swell, the hang, the drop ----------------------------------------

  /// Sizes against the lock at rest: it comes in a little small and swells
  /// past its size.
  static const double scaleFrom = 0.86;
  static const double scalePeak = 1.16;

  /// Swelling, with the turn's own ease, so the two read as one movement.
  static const Duration swell = Duration(milliseconds: 1275);
  static const Curve swellCurve = Cubic(0.33, 1, 0.68, 1);

  /// It hangs at its largest until here.
  static const Duration hang = Duration(milliseconds: 1650);

  /// Then drops, gathering speed like a thing let go, and lands here, with
  /// the turn all but done (under a degree left).
  static const Duration land = Duration(milliseconds: 1920);
  static const Curve dropCurve = Cubic(0.55, 0.055, 0.675, 0.19);

  /// On landing it gives a little, as something heavy set down does, and
  /// comes back to its size.
  static const double give = 0.025;
  static const Duration settle = Duration(milliseconds: 240);

  // ---- The ring ----------------------------------------------------------------

  /// The ring running out from the lock: fast, then slowing as it reaches
  /// the edges.
  static const Duration wave = Duration(milliseconds: 900);
  static const Curve waveCurve = Cubic(0.22, 1, 0.36, 1);

  /// The soft edge between home shown and not yet shown, at the ring.
  static const double waveEdge = 140;

  /// The ring's band, and how far its edges soften (the blur's sigma).
  static const double ringWidth = 60;
  static const double ringSoftness = 20;

  /// When each part of home starts settling, as the ring reaches it: the
  /// wallet, Scan request, the shortcuts.
  static const List<Duration> uiDelays = [
    Duration(milliseconds: 1960),
    Duration(milliseconds: 1980),
    Duration(milliseconds: 2100),
  ];
  static const Duration uiLength = Duration(milliseconds: 600);

  /// Everything, start to end.
  static const Duration total = Duration(milliseconds: 2820);

  static double _ms(Duration t) => t.inMicroseconds / 1000;

  static double _share(Duration t, Duration from, Duration to) =>
      ((_ms(t) - _ms(from)) / (_ms(to) - _ms(from))).clamp(0.0, 1.0);

  /// How far round the lock still is (radians), [t] after it appeared.
  static double yawAt(Duration t) =>
      yaw * (1 - turnCurve.transform(_share(t, Duration.zero, turn)));

  /// The lock's size against its size at rest, [t] after it appeared.
  static double scaleAt(Duration t) {
    if (t < hang) {
      return scaleFrom +
          (scalePeak - scaleFrom) *
              swellCurve.transform(_share(t, Duration.zero, swell));
    }
    if (t < land) {
      return scalePeak -
          (scalePeak - 1) * dropCurve.transform(_share(t, hang, land));
    }
    final p = _share(t, land, land + settle);
    return 1 - give * math.sin(math.pi * p) * (1 - p);
  }

  /// How far the ring has run, 0 at the lock to 1 past the farthest corner;
  /// null before it starts.
  static double? waveAt(Duration t) {
    if (t < land) return null;
    return waveCurve.transform(_share(t, land, land + wave));
  }
}
