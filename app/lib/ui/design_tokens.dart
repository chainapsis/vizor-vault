import 'package:flutter/material.dart';

abstract final class HazeSpacing {
  static const xxs = 4.0;
  static const xs = 8.0;
  static const sm = 12.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const compactInset = 20.0;

  /// The single page inset rule: 24, reduced to 20 below the compact width.
  static double pageInset(double width) =>
      width < HazeSizing.compactWidth ? compactInset : lg;
}

abstract final class HazeSizing {
  static const action = 56.0;
  static const iconTarget = 48.0;
  static const icon = 24.0;
  static const contentWidth = 680.0;
  static const compactWidth = 360.0;
}

abstract final class HazeToggleSizing {
  static const trackWidth = 64.0;
  static const trackHeight = 28.0;
  static const thumbWidth = 40.0;
  static const thumbHeight = 24.0;
  static const inset = 2.0;
  static const border = 1.0;
  static const focusBorder = 2.0;
}

abstract final class HazeRadii {
  static const surface = 16.0;
  static const pill = 999.0;
  static const progress = 3.0;
  static const valueBar = 5.0;
}

abstract final class HazeType {
  static const brandFamily = 'Newsreader';
  static const uiFamily = 'Geist';
  static const valueFamily = 'Geist Mono';
  static const brand = TextStyle(
    fontFamily: brandFamily,
    fontSize: 56,
    fontWeight: FontWeight.w400,
    height: 1.08,
  );
  static const task = TextStyle(
    fontFamily: uiFamily,
    fontSize: 28,
    fontWeight: FontWeight.w500,
    height: 1.2,
  );
  static const amount = TextStyle(
    fontFamily: uiFamily,
    fontSize: 44,
    fontWeight: FontWeight.w500,
    fontFeatures: [FontFeature.tabularFigures()],
    height: 1.12,
  );
  static const value = TextStyle(
    fontFamily: valueFamily,
    fontSize: 13,
    height: 1.6,
  );

  /// Threshold status headlines such as Signed locally; never review or warning titles.
  static const status = TextStyle(
    fontFamily: brandFamily,
    fontSize: 40,
    fontWeight: FontWeight.w400,
    height: 1.08,
  );
  static const action = TextStyle(
    fontFamily: uiFamily,
    fontSize: 14,
    fontWeight: FontWeight.w500,
    fontFeatures: [FontFeature.tabularFigures()],
    letterSpacing: 0,
    height: 1.3,
  );
}

abstract final class HazeMotion {
  static const feedback = Duration(milliseconds: 140);
  static const disclosure = Duration(milliseconds: 200);
  static const page = Duration(milliseconds: 220);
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
