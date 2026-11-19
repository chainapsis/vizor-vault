import 'package:material_ui/material_ui.dart';

abstract final class VaultSpacing {
  static const xxs = 4.0;
  static const xs = 8.0;
  static const sm = 12.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const compactInset = 16.0;

  /// Shared mobile gutter from the approved Vizor language.
  static double pageInset(double width) => compactInset;
}

abstract final class VaultSizing {
  static const action = 50.0;
  static const primaryAction = 56.0;
  static const slider = 56.0;
  static const iconTarget = 48.0;
  static const icon = 24.0;
  static const contentWidth = 680.0;
}

abstract final class VaultToggleSizing {
  static const trackWidth = 64.0;
  static const trackHeight = 28.0;
  static const thumbWidth = 40.0;
  static const thumbHeight = 24.0;
  static const inset = 2.0;
  static const border = 1.0;
  static const focusBorder = 2.0;
}

abstract final class VaultRadii {
  static const surface = 16.0;
  static const cameraQr = 24.0;
  static const approval = 28.0;
  static const pill = 999.0;
  static const progress = 3.0;
  static const valueBar = 5.0;
}

/// Floating modal values shared with Vizor's mobile modal surface.
abstract final class VaultSheetTokens {
  static const margin = 16.0;
  static const radius = 32.0;
  static const top = 32.0;
  static const bottom = 24.0;
  static const side = 20.0;
  static const titleGap = 16.0;
  static const titleClearance = 40.0;
  static const closeTop = 15.5;
  static const closeSize = 32.0;
  static const closeGlyph = 20.0;
  static const topClearance = 72.0;
  static const avatarSize = 52.0;
  static const inputRadius = 12.0;
  static const inputHeight = 52.0;
  static const scrim = Color(0x80141818);
  static const enter = Duration(milliseconds: 200);
  static const exit = Duration(milliseconds: 160);
  static const shadows = [
    BoxShadow(color: Color(0x14000000), offset: Offset(0, 14), blurRadius: 28),
    BoxShadow(color: Color(0x08000000), offset: Offset(0, -6), blurRadius: 12),
    BoxShadow(color: Color(0x0F000000), offset: Offset(0, 2), blurRadius: 8),
  ];
  static const title = TextStyle(
    fontFamily: VaultType.uiFamily,
    fontSize: 18,
    height: 26 / 18,
    fontWeight: FontWeight.w600,
  );
  static const groupTitle = TextStyle(
    fontFamily: VaultType.uiFamily,
    fontSize: 16,
    height: 22 / 16,
    fontWeight: FontWeight.w600,
  );
}

abstract final class VaultType {
  static const brandFamily = 'Young Serif';
  static const uiFamily = 'Geist';
  static const valueFamily = 'Geist Mono';
  static const topBar = TextStyle(
    fontFamily: uiFamily,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    height: 26 / 18,
    letterSpacing: -.24,
  );
  static const brand = TextStyle(
    fontFamily: brandFamily,
    fontSize: 56,
    fontWeight: FontWeight.w400,
    fontFeatures: [FontFeature.liningFigures()],
    height: 1.08,
  );
  static const task = TextStyle(
    fontFamily: brandFamily,
    fontSize: 24,
    fontWeight: FontWeight.w400,
    fontFeatures: [FontFeature.liningFigures()],
    height: 28 / 24,
    letterSpacing: -.4,
  );
  static const amount = TextStyle(
    fontFamily: brandFamily,
    fontSize: 32,
    fontWeight: FontWeight.w400,
    fontFeatures: [FontFeature.liningFigures()],
    height: 38 / 32,
  );
  static const value = TextStyle(
    fontFamily: valueFamily,
    fontSize: 13,
    height: 1.6,
  );

  /// Centered short-status titles; review titles use the task role.
  static const status = TextStyle(
    fontFamily: brandFamily,
    fontSize: 28,
    fontWeight: FontWeight.w400,
    fontFeatures: [FontFeature.liningFigures()],
    height: 32 / 28,
  );
  static const action = TextStyle(
    fontFamily: uiFamily,
    fontSize: 16,
    fontWeight: FontWeight.w500,
    fontFeatures: [FontFeature.tabularFigures()],
    letterSpacing: 0,
    height: 1.3,
  );
}

abstract final class VaultMotion {
  static const loadingDelay = Duration(milliseconds: 300);
  static const feedback = Duration(milliseconds: 140);
  static const disclosure = Duration(milliseconds: 200);
  static const page = Duration(milliseconds: 220);

  /// Card and scrim exit in sequence; the presentation wait cannot exceed them.
  static final scanCardExit = page * 2;
  static const paperReveal = Duration(milliseconds: 1200);
  static const enter = Curves.easeOutCubic;
  static const exit = Curves.easeInCubic;

  static bool reduced(BuildContext context) {
    final media = MediaQuery.of(context);
    return media.disableAnimations ||
        media.accessibleNavigation ||
        View.of(context).platformDispatcher.accessibilityFeatures.reduceMotion;
  }
}

abstract final class VaultDraftSurface {
  static const shadows = [
    BoxShadow(color: Color(0x0D141818), blurRadius: 1),
    BoxShadow(color: Color(0x0D141818), offset: Offset(0, 2), blurRadius: 4),
    BoxShadow(color: Color(0x0D141818), offset: Offset(0, 1), blurRadius: 2),
  ];
}
