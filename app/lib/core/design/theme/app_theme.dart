import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'design_tokens.dart';
import 'theme.dart';
import 'tokens.dart';
import 'typography.dart' as foundation;
import 'vizor_palette.dart';

abstract final class AppColors {
  static const toggleThumb = Color(0xFFFFFFFF);
  // Approved component and artwork colors; widget call sites use these exact tokens.
  static const walletAppIconFill = Color(0xFFB90A4A);
  static const readinessGround = Color(0xFF0F0F0F);
  static const vaultLockPink = Color(0xFFEE568D);
  static const offlineAirplaneFill = Color(0xFFFD7E35);
  static const lightPrimary = VizorNeutral.p800Light;
  static const connectionPhoneOutline = Color(0xFFA9ABAB);
  static const recipientShieldedDark = Color(0xFFCF92A8);
  static const cautionInkDark = VaultAmber.inkDark;
  static const cautionInkLight = VaultAmber.inkLight;
  static const cautionSurfaceDark = VaultAmber.softDark;
  static const cautionSurfaceLight = VaultAmber.softLight;
  static const darkOffTrack = Color(0xFF3D4242);
  static const scanTrackLight = Color(0xFFE1E1E1);
  static const cameraTrack = Color(0xFF3A4040);
  static const inputErrorLight = Color(0xFFB3261E);
  static const checkedLight = Color(0xFF007F49);
  static const availableDark = Color(0xFF83D9AC);
  static const destructiveTrack = Color(0xFFF6ECF9);
  static const cameraBusyShade = Color(0xB3000000);

  static const accent = Color(0xFFA83861);
  static const primaryPressed = Color(0xFF862D4E);
  static const destructiveButton = Color(0xFF772E89);
  static const destructiveButtonPressed = Color(0xFF5E2673);
  static const destructiveFocusLight = Color(0xFF9338A7);
  static const onDestructiveButton = Color(0xFFE6C5EC);
  static const darkSeal = Color(0xFFD9718F);
  static const darkGround = VizorNeutral.p50Dark;
  static const darkBase = VizorNeutral.p100Dark;
  static const darkRaised = VizorNeutral.p150Dark;
  static const darkSecondaryPressed = VizorNeutral.p200Dark;
  static const darkHeading = VizorNeutral.p900Dark;
  static const darkBody = VizorNeutral.p900Dark;
  static const darkSecondary = VizorNeutral.p600Dark;
  static const darkBorder = VizorNeutral.p150Dark;
  static const darkControlOutline = Color(0xFF858686);
  static const lightGround = VizorNeutral.p50Light;
  static const lightBase = VizorNeutral.p0Light;
  static const lightRaised = VizorNeutral.p100Light;
  static const lightHeading = VizorNeutral.p900Light;
  static const lightBody = VizorNeutral.p900Light;
  static const lightSecondary = VizorNeutral.p600Light;
  static const lightBorder = VizorNeutral.p150Light;
  static const lightControlOutline = Color(0xFF858686);
  static const positive = Color(0xFF7EC5A0);
  static const lightPositive = Color(0xFF226C52);
  static const warning = VaultAmber.inkDark;
  static const lightWarning = VaultAmber.inkLight;
  static const lightPlumForeground = Color(0xFF772E89);
  static const darkPlumForeground = Color(0xFFC48AD4);
  static const destructive = Color(0xFFED9FA7);
  static const lightDestructive = Color(0xFF963E49);
}

bool _assetLicensesRegistered = false;

void _registerAssetLicenses() {
  if (_assetLicensesRegistered) return;
  _assetLicensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Geist',
      'Geist Mono',
    ], await rootBundle.loadString('assets/fonts/licenses/OFL-Geist.txt'));
    yield LicenseEntryWithLineBreaks([
      'Young Serif',
    ], await rootBundle.loadString('assets/fonts/licenses/OFL-YoungSerif.txt'));
    yield LicenseEntryWithLineBreaks([
      'Paper Shaders liquid-metal',
    ], await rootBundle.loadString('shaders/APACHE-2.0.txt'));
    yield LicenseEntryWithLineBreaks(
      ['Material Symbols Rounded'],
      await rootBundle.loadString(
        'assets/fonts/licenses/Apache-2.0-MaterialSymbols.txt',
      ),
    );
  });
}

ThemeData buildAppTheme(Brightness brightness, {TargetPlatform? platform}) {
  _registerAssetLicenses();
  final dark = brightness == Brightness.dark;
  final colors = dark ? VaultColors.dark : VaultColors.light;
  final type = foundation.VaultType.forPlatform(
    platform ?? defaultTargetPlatform,
  );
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
  final primaryButton = colors.primary;
  final onPrimary = colors.onPrimary;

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
        fontFamily: type.body.fontFamily,
        bodyColor: body,
        displayColor: heading,
      )
      .copyWith(
        displaySmall: TextStyle(
          fontFamily: type.body.fontFamily,
          fontWeight: FontWeight.w500,
          fontSize: 36,
          height: 1.12,
          color: heading,
        ),
        headlineMedium: VaultType.task.copyWith(
          fontFamily: type.title.fontFamily,
          color: heading,
        ),
        headlineSmall: TextStyle(
          fontFamily: type.body.fontFamily,
          fontWeight: FontWeight.w500,
          fontSize: 22,
          height: 1.2,
          color: heading,
        ),
        titleLarge: VaultType.task.copyWith(
          fontFamily: type.title.fontFamily,
          color: heading,
        ),
        titleMedium: TextStyle(
          fontFamily: type.body.fontFamily,
          fontWeight: FontWeight.w500,
          fontSize: 16,
          height: 1.3,
          color: heading,
        ),
        bodyLarge: TextStyle(
          fontFamily: type.body.fontFamily,
          fontSize: 16,
          height: 1.5,
          color: body,
        ),
        bodyMedium: TextStyle(
          fontFamily: type.body.fontFamily,
          fontSize: 14,
          height: 1.5,
          color: body,
        ),
        bodySmall: TextStyle(
          fontFamily: type.body.fontFamily,
          fontSize: 13,
          height: 1.45,
          color: secondary,
        ),
        labelSmall: TextStyle(
          fontFamily: type.body.fontFamily,
          fontSize: 13,
          height: 1.45,
          color: secondary,
        ),
        labelLarge: TextStyle(
          fontFamily: type.body.fontFamily,
          fontWeight: FontWeight.w600,
          fontSize: 16,
          height: 1.25,
          color: heading,
        ),
        labelMedium: TextStyle(
          fontFamily: type.body.fontFamily,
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
    platform: platform,
    fontFamily: type.body.fontFamily,
    extensions: [VaultTheme(colors: colors, text: type)],
    iconTheme: IconThemeData(
      color: colors.ink,
      fill: 1,
      weight: 400,
      grade: 0,
      opticalSize: 24,
    ),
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
        textStyle: VaultType.action.copyWith(fontFamily: type.body.fontFamily),
      ).copyWith(animationDuration: VaultMotion.feedback),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(VaultSizing.action),
            foregroundColor: heading,
            shape: const StadiumBorder(),
            textStyle: VaultType.action.copyWith(
              fontFamily: type.body.fontFamily,
            ),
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
        textStyle: VaultType.action.copyWith(fontFamily: type.body.fontFamily),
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
  Color get mutedIcon => Theme.of(this).brightness == Brightness.dark
      ? AppColors.darkControlOutline
      : AppColors.lightControlOutline;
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
