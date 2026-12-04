import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Haptics mark meaningful visual changes. A stronger result replaces any
/// light tap queued in the same event, so one action is felt once.
abstract final class Haptics {
  // ---- Choices and actions (light) -------------------------------------------

  /// A keypad digit, or a step passed on a dial: the faintest click.
  static void select() => _light(0, HapticFeedback.selectionClick);

  /// A main action was taken.
  static void tap() => _light(1, HapticFeedback.lightImpact);

  /// A different picture or option was chosen.
  static void pick() => _light(2, HapticFeedback.mediumImpact);

  /// A checkbox or switch changed: one light impact, equally on and off.
  /// A control with its own light haptic owns that feedback instead.
  static void toggle() => _light(1, HapticFeedback.lightImpact);

  // ---- Things moving ---------------------------------------------------------

  /// One beat in a run, such as words appearing one after another, or a code
  /// read by the camera.
  static void tick() => _now(HapticFeedback.mediumImpact);

  /// Something with weight moved: a card turning over, the vault locking.
  static void thud() => _now(HapticFeedback.heavyImpact);

  // ---- How it came out -------------------------------------------------------

  /// Something finished well: unlocked, signed, set, checked and found right.
  static void success() => _now(
    _apple ? HapticFeedback.successNotification : HapticFeedback.mediumImpact,
  );

  /// Something needs the person's attention, and nothing was done wrong by
  /// them: a request refused, the phone found online, a risk taken on.
  static void warning() => _now(
    _apple ? HapticFeedback.warningNotification : HapticFeedback.heavyImpact,
  );

  /// Something was rejected: a wrong PIN, a wrong word, an address that
  /// isn't this vault's.
  static Future<void> error() =>
      _now(_apple ? HapticFeedback.errorNotification : _twoHeavy);

  // ---- The app's own two -----------------------------------------------------

  static const MethodChannel _strong = MethodChannel(
    'com.keplr.vizor.vault/home_presentation',
  );

  /// One crisp, full-power knock: Scan request, the key seating in the lock,
  /// a slide let go at its end.
  static Future<void> knock() =>
      _now(() => _playStrong('knock', HapticFeedback.heavyImpact));

  /// The padlock's shackle popping open: clunk, rumble, second hit.
  static Future<void> unlock() => _now(() => _playStrong('unlock', _twoHeavy));

  // ---- One action, one haptic ------------------------------------------------

  /// The light haptic waiting for the end of this turn, and its weight.
  static Future<void> Function()? _held;
  static int _heldWeight = -1;

  /// Something heavier has played in this turn.
  static bool _outweighed = false;
  static bool _turnOpen = false;

  /// Plays [play] at the end of this turn, unless something heavier is asked
  /// for before then. Of two light ones, the heavier is kept.
  static void _light(int weight, Future<void> Function() play) {
    if (_outweighed) return;
    if (weight > _heldWeight) {
      _held = play;
      _heldWeight = weight;
    }
    _openTurn();
  }

  /// Plays [play] now, in place of any light haptic of this turn.
  static Future<void> _now(Future<void> Function() play) {
    _held = null;
    _heldWeight = -1;
    _outweighed = true;
    _openTurn();
    return play();
  }

  static void _openTurn() {
    if (_turnOpen) return;
    _turnOpen = true;
    scheduleMicrotask(() {
      final play = _held;
      _held = null;
      _heldWeight = -1;
      _outweighed = false;
      _turnOpen = false;
      if (play != null) {
        unawaited(play());
      }
    });
  }

  // ---- Platforms -------------------------------------------------------------

  /// The three outcome haptics are UIKit's own on iOS. Elsewhere they are
  /// built from impacts: Android's equivalents do nothing before API 30, and
  /// its "warning" is a keyboard tap.
  static bool get _apple => defaultTargetPlatform == TargetPlatform.iOS;

  static Future<void> _twoHeavy() async {
    await HapticFeedback.heavyImpact();
    await Future<void>.delayed(const Duration(milliseconds: 90));
    await HapticFeedback.heavyImpact();
  }

  /// On iOS, the registered Home Core Haptics patterns at full intensity; elsewhere, or if that's unavailable,
  /// Flutter's heavy impact.
  static Future<void> _playStrong(
    String pattern,
    Future<void> Function() fallback,
  ) async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        await _strong.invokeMethod<Object?>(pattern, const {'version': 1});
        return;
      } on PlatformException {
        // A device without the custom effect uses its standard impact.
      } on MissingPluginException {
        // Native side not registered (e.g. a test); use the fallback.
      }
    }
    await fallback();
  }
}
