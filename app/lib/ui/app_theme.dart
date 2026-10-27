import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'design_tokens.dart';

abstract final class AppColors {
  static const toggleThumb = Color(0xFFFFFFFF);
  static const accent = Color(0xFFA83861);
  static const darkSeal = Color(0xFFD9718F);
  static const darkGround = Color(0xFF151B1D);
  static const darkBase = Color(0xFF1D2527);
  static const darkRaised = Color(0xFF283235);
  static const darkHeading = Color(0xFFF2F1EA);
  static const darkBody = Color(0xFFC5CDCD);
  static const darkSecondary = Color(0xFF98A5A5);
  static const darkBorder = Color(0xFF3C484A);
  static const darkControlOutline = Color(0xFF637477);
  static const lightGround = Color(0xFFF8F7F3);
  static const lightBase = Color(0xFFF0F1ED);
  static const lightRaised = Color(0xFFE7ECE8);
  static const lightHeading = Color(0xFF1F2B2D);
  static const lightBody = Color(0xFF425457);
  static const lightSecondary = Color(0xFF5E6C6F);
  static const lightBorder = Color(0xFFCBD4D0);
  static const lightControlOutline = Color(0xFF7D8E90);
  static const positive = Color(0xFF7EC5A0);
  static const lightPositive = Color(0xFF226C52);
  static const warning = Color(0xFFD7B481);
  static const lightWarning = Color(0xFF825B29);
  static const destructive = Color(0xFFED9FA7);
  static const lightDestructive = Color(0xFF963E49);
}

ThemeData buildAppTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final ground = dark ? AppColors.darkGround : AppColors.lightGround;
  final base = dark ? AppColors.darkBase : AppColors.lightBase;
  final raised = dark ? AppColors.darkRaised : AppColors.lightRaised;
  final heading = dark ? AppColors.darkHeading : AppColors.lightHeading;
  final body = dark ? AppColors.darkBody : AppColors.lightBody;
  final secondary = dark ? AppColors.darkSecondary : AppColors.lightSecondary;
  final border = dark ? AppColors.darkBorder : AppColors.lightBorder;
  final controlOutline = dark
      ? AppColors.darkControlOutline
      : AppColors.lightControlOutline;
  final primaryButton = dark ? AppColors.lightRaised : const Color(0xFF283334);
  final onPrimary = dark ? AppColors.darkGround : AppColors.lightGround;

  final scheme = ColorScheme(
    brightness: brightness,
    primary: primaryButton,
    onPrimary: onPrimary,
    secondary: dark ? AppColors.darkSeal : AppColors.accent,
    onSecondary: dark ? AppColors.darkGround : AppColors.lightGround,
    tertiary: dark ? AppColors.positive : AppColors.lightPositive,
    onTertiary: ground,
    error: dark ? AppColors.destructive : AppColors.lightDestructive,
    onError: dark ? AppColors.darkGround : Colors.white,
    surface: base,
    onSurface: heading,
    outline: border,
    surfaceContainerHighest: raised,
  );

  final textTheme = ThemeData(brightness: brightness).textTheme
      .apply(
        fontFamily: HazeType.uiFamily,
        bodyColor: body,
        displayColor: heading,
      )
      .copyWith(
        displaySmall: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 36,
          height: 1.12,
          color: heading,
        ),
        headlineMedium: HazeType.task.copyWith(color: heading),
        headlineSmall: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 22,
          height: 1.2,
          color: heading,
        ),
        titleLarge: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w600,
          fontSize: 18,
          height: 1.3,
          color: heading,
        ),
        titleMedium: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 16,
          height: 1.3,
          color: heading,
        ),
        bodyLarge: TextStyle(
          fontFamily: 'Geist',
          fontSize: 16,
          height: 1.5,
          color: body,
        ),
        bodyMedium: TextStyle(
          fontFamily: 'Geist',
          fontSize: 14,
          height: 1.5,
          color: body,
        ),
        bodySmall: TextStyle(
          fontFamily: 'Geist',
          fontSize: 13,
          height: 1.45,
          color: secondary,
        ),
        labelSmall: TextStyle(
          fontFamily: 'Geist',
          fontSize: 13,
          height: 1.45,
          color: secondary,
        ),
        labelLarge: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w600,
          fontSize: 14,
          height: 1.25,
          color: heading,
        ),
        labelMedium: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 13,
          height: 1.45,
          color: secondary,
        ),
      );

  return ThemeData(
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: ground,
    useMaterial3: true,
    fontFamily: HazeType.uiFamily,
    textTheme: textTheme,
    appBarTheme: AppBarTheme(
      backgroundColor: ground,
      foregroundColor: heading,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: textTheme.titleLarge,
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: brightness,
      ),
    ),
    dividerColor: border,
    dividerTheme: DividerThemeData(color: border, thickness: 1, space: 1),
    chipTheme: ChipThemeData(
      backgroundColor: base,
      selectedColor: raised,
      secondarySelectedColor: raised,
      disabledColor: base,
      checkmarkColor: heading,
      labelStyle: textTheme.labelLarge,
      secondaryLabelStyle: textTheme.labelLarge,
      side: BorderSide(color: controlOutline),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HazeRadii.surface),
      ),
    ),
    cardTheme: CardThemeData(
      color: base,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HazeRadii.surface),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(HazeRadii.surface),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(HazeSizing.action),
        shape: const StadiumBorder(),
        textStyle: HazeType.action,
      ).copyWith(animationDuration: HazeMotion.feedback),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(HazeSizing.action),
            foregroundColor: heading,
            shape: const StadiumBorder(),
            textStyle: HazeType.action,
          ).copyWith(
            animationDuration: HazeMotion.feedback,
            side: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) return null;
              return BorderSide(color: controlOutline);
            }),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: const StadiumBorder(),
        foregroundColor: heading,
        textStyle: HazeType.action,
      ).copyWith(animationDuration: HazeMotion.feedback),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size.square(HazeSizing.iconTarget),
        shape: const StadiumBorder(),
        foregroundColor: heading,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return null;
        if (states.contains(WidgetState.disabled)) {
          return secondary.withValues(alpha: 0.48);
        }
        return controlOutline;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return null;
        if (states.contains(WidgetState.disabled)) {
          return raised.withValues(alpha: 0.48);
        }
        return raised;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return null;
        if (states.contains(WidgetState.disabled)) {
          return controlOutline.withValues(alpha: 0.48);
        }
        return controlOutline;
      }),
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      expansionAnimationStyle: AnimationStyle(
        duration: HazeMotion.disclosure,
        reverseDuration: HazeMotion.feedback,
        curve: HazeMotion.enter,
        reverseCurve: HazeMotion.exit,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: base,
      indicatorColor: raised,
      iconTheme: WidgetStatePropertyAll(IconThemeData(color: heading)),
      elevation: 0,
      height: 68,
      labelTextStyle: WidgetStatePropertyAll(textTheme.labelMedium),
    ),
  );
}

extension AppThemeContext on BuildContext {
  Color get groupedSurface => Theme.of(this).colorScheme.surface;
  Color get raisedSurface => Theme.of(this).colorScheme.surfaceContainerHighest;
  Color get secondaryText => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkSecondary
      : AppColors.lightSecondary;
  Color get positiveMark => Theme.of(this).colorScheme.tertiary;
  Color get warningMark => Theme.of(this).brightness == Brightness.dark
      ? AppColors.warning
      : AppColors.lightWarning;

  /// The crimson seal: hold-to-sign progress and the Signed locally seal only.
  Color get seal => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkSeal
      : AppColors.accent;
  Color get onSeal => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkGround
      : AppColors.lightGround;
}
