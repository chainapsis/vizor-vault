import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

abstract final class AppColors {
  static const accent = Color(0xFFA83861);
  static const darkGround = Color(0xFF1B1F1F);
  static const darkBase = Color(0xFF232828);
  static const darkRaised = Color(0xFF2D3232);
  static const darkHeading = Color(0xFFFFFFFF);
  static const darkBody = Color(0xFFC2C3C3);
  static const darkSecondary = Color(0xFFA3A4A4);
  static const darkBorder = Color(0xFF4D5252);
  static const lightGround = Color(0xFFFFFFFF);
  static const lightBase = Color(0xFFF7F7F7);
  static const lightRaised = Color(0xFFEBEBEB);
  static const lightHeading = Color(0xFF141818);
  static const lightBody = Color(0xFF4D5252);
  static const lightSecondary = Color(0xFF626767);
  static const lightBorder = Color(0xFFD4D4D4);
  static const positive = Color(0xFF3BD38B);
  static const warning = Color(0xFFCD9F64);
  static const destructive = Color(0xFFB85BC8);
  static const lightDestructive = Color(0xFFAB40BF);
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
  final primaryButton = dark
      ? const Color(0xFFF7F7F7)
      : const Color(0xFF2E3232);
  final onPrimary = dark ? AppColors.darkGround : AppColors.lightRaised;

  final scheme = ColorScheme(
    brightness: brightness,
    primary: primaryButton,
    onPrimary: onPrimary,
    secondary: AppColors.accent,
    onSecondary: Colors.white,
    error: dark ? AppColors.destructive : AppColors.lightDestructive,
    onError: Colors.white,
    surface: base,
    onSurface: heading,
    outline: border,
    surfaceContainerHighest: raised,
  );

  final textTheme = ThemeData(brightness: brightness).textTheme
      .apply(fontFamily: 'Geist', bodyColor: body, displayColor: heading)
      .copyWith(
        displaySmall: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 36,
          height: 1.12,
          color: heading,
        ),
        headlineMedium: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 28,
          height: 1.2,
          color: heading,
        ),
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
    fontFamily: 'Geist',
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
    cardTheme: CardThemeData(
      color: base,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: textTheme.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        foregroundColor: heading,
        side: BorderSide(color: border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: textTheme.labelLarge,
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
  Color get addressSurface => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkGround
      : AppColors.lightBase;
  Color get groupedSurface => Theme.of(this).colorScheme.surface;
  Color get raisedSurface => Theme.of(this).colorScheme.surfaceContainerHighest;
  Color get secondaryText => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkSecondary
      : AppColors.lightSecondary;
}
