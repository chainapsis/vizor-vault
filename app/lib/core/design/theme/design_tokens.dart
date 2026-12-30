import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

export 'tokens.dart' show VaultSpace, VaultRadius;
export 'typography.dart' show VaultType;

// QR player parts refer to these names through their library import.
typedef VaultSpacing = VaultSpace;
typedef VaultRadii = VaultRadius;

abstract final class VaultSizing {
  static const action = 50.0;
  // Nikita's lib/core/widgets/vault_button.dart:84.
  static const primaryAction = 54.0;
  static const slider = 56.0;
  static const iconTarget = 48.0;
  static const circularButton = 40.0;
  static const icon = 24.0;
  static const contentWidth = 680.0;
}

/// Floating modal values shared with Vizor's mobile modal surface.
abstract final class VaultSheetTokens {
  /// Equal side and bottom clearance for the floating card.
  static const margin = 16.0;

  /// Continuous corners on every edge of the card.
  static const radius = 32.0;
  static const top = 32.0;
  static const bottom = 24.0;
  static const side = 16.0;
  static const titleGap = 16.0;

  /// Clear the trailing hit target while the heading stays at the start.
  static const titleClearance = 48.0;
  static const closeTop = 7.5;
  static const closeEnd = 8.0;
  static const closeSize = 48.0;
  static const closeGlyph = 20.0;
  static const gripTop = 8.0;
  static const gripWidth = 36.0;
  static const gripHeight = 5.0;
  static const topClearance = 72.0;
  static const avatarSize = 52.0;
  static const inputRadius = 12.0;
  static const scrim = Color(0x80141818);
  static const enter = VaultMotion.disclosure;
  static const exit = VaultMotion.disclosure;
  static const title = TextStyle(
    fontSize: 22,
    height: 28 / 22,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.35,
  );
  static const groupTitle = TextStyle(
    fontSize: 16,
    height: 22 / 16,
    fontWeight: FontWeight.w600,
  );
}

abstract final class VaultMotion {
  // Adapted from Nikita’s lib/core/theme/motion.dart.
  // Source SHA-256: baef4eb900821db79dbf42b4a0b293c130e0ec2c7253975d7b3f19f32effb6af.
  /// Strong ease-out for anything entering or responding to input.
  static const Curve easeOut = Cubic(0.23, 1, 0.32, 1);

  /// Strong ease-in-out for things moving on screen.
  static const Curve easeInOut = Cubic(0.77, 0, 0.175, 1);

  static const Duration press = Duration(milliseconds: 120);
  static const Duration quick = Duration(milliseconds: 180);
  static const Duration base = Duration(milliseconds: 260);
  static const Duration entrance = Duration(milliseconds: 420);

  /// Delay between staggered items.
  static const Duration stagger = Duration(milliseconds: 45);

  /// How long a screen that has just opened takes to come to rest. The
  /// keyboard waits this long before it is called up.
  static const Duration settle = Duration(milliseconds: 450);

  /// Apple-style spring from damping ratio and response (seconds).
  static SpringDescription spring({
    double damping = 1.0,
    double response = 0.4,
  }) {
    const mass = 1.0;
    final stiffness = math.pow(2 * math.pi / response, 2).toDouble() * mass;
    final damp = 4 * math.pi * damping * mass / response;
    return SpringDescription(mass: mass, stiffness: stiffness, damping: damp);
  }

  static const drawer = Cubic(0.32, 0.72, 0, 1);
  static const shortFade = Duration(milliseconds: 160);
  static const swap = Duration(milliseconds: 240);
  static const quizEntry = Duration(milliseconds: 280);
  static const addressPage = Duration(milliseconds: 300);
  static const pinShuffle = Duration(milliseconds: 340);
  static const toastEnter = Duration(milliseconds: 350);
  static const stepProgress = Duration(milliseconds: 520);

  static const loadingDelay = Duration(milliseconds: 300);
  static const feedback = Duration(milliseconds: 140);
  static const disclosure = Duration(milliseconds: 200);
  static const page = Duration(milliseconds: 220);

  /// Bound the presentation wait independently of the visible fade duration.
  static final scanCardExit = page * 2;
  static const paperReveal = Duration(milliseconds: 1200);
  static const enter = Curves.easeOutCubic;
  static const exit = Curves.easeInCubic;

  /// Depends on these settings alone. Depending on all of [MediaQuery] would
  /// rebuild every caller on each frame of a moving keyboard.
  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.accessibleNavigationOf(context) ||
      // Rebuilds the caller when Reduce Motion changes. The platform still has
      // the value where a screen replaces its media data without this field.
      MediaQuery.reduceMotionOf(context) ||
      View.of(context).platformDispatcher.accessibilityFeatures.reduceMotion;
}
