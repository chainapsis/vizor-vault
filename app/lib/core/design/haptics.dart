// Adapted from Nikita’s Vault UI: lib/core/haptics.dart.
// Source SHA-256: 62353584ba717ea51608df74549d50bf9eeedbee06f364a64ab54178f5d62102.
import 'package:flutter/services.dart';

/// Haptics are reserved for meaningful moments: a commit, a toggle, an error,
/// a success. They fire on the same frame as the visual change they confirm.
abstract final class Haptics {
  /// A primary action was committed.
  static void tap() => HapticFeedback.lightImpact();

  /// A discrete selection changed (checkbox, radio, keypad digit).
  static void select() => HapticFeedback.selectionClick();

  /// Something finished well.
  static void success() => HapticFeedback.mediumImpact();

  /// One beat in a run, such as words appearing one after another.
  static void tick() => HapticFeedback.mediumImpact();

  /// Something with weight moved, such as a card turning over.
  static void thud() => HapticFeedback.heavyImpact();

  /// Something was rejected (wrong PIN, wrong word).
  static Future<void> error() async {
    await HapticFeedback.heavyImpact();
    await Future<void>.delayed(const Duration(milliseconds: 90));
    await HapticFeedback.heavyImpact();
  }
}
