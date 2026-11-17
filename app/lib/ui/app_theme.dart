import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'design_tokens.dart';

abstract final class AppColors {
  static const toggleThumb = Color(0xFFFFFFFF);
  // Approved component and artwork colors; widget call sites use these exact tokens.
  static const walletAppIconFill = Color(0xFFB90A4A);
  static const vaultAppIconFill = Color(0xFF3A3A3A);
  static const offlineAirplaneFill = Color(0xFFFD7E35);
  static const lightPrimary = Color(0xFF2E3232);
  static const connectionPhoneOutline = Color(0xFFA9ABAB);
  static const qrTrack = Color(0xFFD5D6D6);
  static const recipientShieldedDark = Color(0xFFCF92A8);
  static const cautionInkDark = Color(0xFFE6C48F);
  static const cautionInkLight = Color(0xFF6B4A1F);
  static const cautionSurfaceDark = Color(0xFF362B1C);
  static const cautionSurfaceLight = Color(0xFFFBF1E2);
  static const darkOffTrack = Color(0xFF3D4242);
  static const scanTrackLight = Color(0xFFE1E1E1);
  static const cameraTrack = Color(0xFF3A4040);
  static const inputErrorLight = Color(0xFFB3261E);
  static const checkedLight = Color(0xFF007F49);
  static const availableDark = Color(0xFF83D9AC);
  static const destructiveTrack = Color(0xFFF6ECF9);
  static const cameraBusyShade = Color(0xB3000000);
  static const cameraSpinnerTrack = Color(0x66FFFFFF);
  static const sheetOutline = Color(0x26FFFFFF);
  static const homeDialGroundGlow = Color(0xFF262B2B);
  static const homeDialMajorTick = Color(0xFF8E9292);
  static const homeDialOutline = Color(0xFF3A3F3F);
  static const homeDialKnobGlow = Color(0xFF6A6F6F);
  static const homeHeaderShade = Color(0xB3141818);
  static const welcomeGround = Color(0xFF030303);
  static const welcomeClearGround = Color(0x00030303);
  static const welcomeScrim = Color(0xD9030303);
  static const welcomeCaption = Color(0xFFE0E0E0);
  static const welcomeRestoreOutline = Color(0x73EDE3CC);
  static const welcomePrimary = Color(0xFFEDE3CC);
  static const welcomePrimaryInk = Color(0xFF1E1A16);

  static const accent = Color(0xFFA83861);
  static const darkSeal = Color(0xFFD9718F);
  static const darkGround = Color(0xFF1B1F1F);
  static const darkBase = Color(0xFF232828);
  static const darkRaised = Color(0xFF2D3232);
  static const darkHeading = Color(0xFFFFFFFF);
  static const darkBody = Color(0xFFC2C3C3);
  static const darkSecondary = Color(0xFFA3A4A4);
  static const darkBorder = Color(0xFF2D3232);
  static const darkControlOutline = Color(0xFF858686);
  static const lightGround = Color(0xFFF7F7F7);
  static const lightBase = Color(0xFFFFFFFF);
  static const lightRaised = Color(0xFFEBEBEB);
  static const lightHeading = Color(0xFF141818);
  static const lightBody = Color(0xFF4D5252);
  static const lightSecondary = Color(0xFF626767);
  static const lightBorder = Color(0xFFEBEBEB);
  static const lightControlOutline = Color(0xFF858686);
  static const positive = Color(0xFF7EC5A0);
  static const lightPositive = Color(0xFF226C52);
  static const warning = Color(0xFFD7B481);
  static const lightWarning = Color(0xFF825B29);
  static const lightPlumForeground = Color(0xFF772E89);
  static const darkPlumForeground = Color(0xFFC48AD4);
  static const destructive = Color(0xFFED9FA7);
  static const lightDestructive = Color(0xFF963E49);
}

bool _fontLicenseRegistered = false;

void _registerFontLicense() {
  if (_fontLicenseRegistered) return;
  _fontLicenseRegistered = true;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Young Serif',
    ], await rootBundle.loadString('assets/fonts/YoungSerif-OFL.txt'));
  });
}

ThemeData buildAppTheme(Brightness brightness) {
  _registerFontLicense();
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
  final primaryButton = dark ? AppColors.lightGround : AppColors.lightPrimary;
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
        fontFamily: VaultType.uiFamily,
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
        headlineMedium: VaultType.task.copyWith(color: heading),
        headlineSmall: TextStyle(
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
          fontSize: 22,
          height: 1.2,
          color: heading,
        ),
        titleLarge: VaultType.task.copyWith(color: heading),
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
          fontSize: 16,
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
    fontFamily: VaultType.uiFamily,
    textTheme: textTheme,
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: raised,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: ground,
      foregroundColor: heading,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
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
        borderRadius: BorderRadius.circular(VaultRadii.surface),
      ),
    ),
    cardTheme: CardThemeData(
      color: base,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(VaultRadii.surface),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(VaultRadii.surface),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(VaultSizing.primaryAction),
        shape: const StadiumBorder(),
        textStyle: VaultType.action,
      ).copyWith(animationDuration: VaultMotion.feedback),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(VaultSizing.action),
            foregroundColor: heading,
            shape: const StadiumBorder(),
            textStyle: VaultType.action,
          ).copyWith(
            animationDuration: VaultMotion.feedback,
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
        textStyle: VaultType.action,
      ).copyWith(animationDuration: VaultMotion.feedback),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size.square(VaultSizing.iconTarget),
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
        duration: VaultMotion.disclosure,
        reverseDuration: VaultMotion.feedback,
        curve: VaultMotion.enter,
        reverseCurve: VaultMotion.exit,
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
  Color get insignificantZero => AppColors.lightControlOutline;
  Color get positiveMark => Theme.of(this).colorScheme.tertiary;

  /// Positive reading text on the selected theme's ground and card surfaces.
  Color get positiveText => Theme.of(this).brightness == Brightness.dark
      ? AppColors.positive
      : AppColors.checkedLight;
  Color get plumForeground => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkPlumForeground
      : AppColors.lightPlumForeground;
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
