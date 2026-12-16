import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'design_tokens.dart';
import 'theme.dart';
import 'tokens.dart';
import 'typography.dart' as foundation;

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
  final ground = colors.canvas;
  final base = colors.surface;
  final raised = colors.surfaceSunken;
  final heading = colors.ink;
  final body = colors.ink;
  final secondary = colors.inkSecondary;
  final border = colors.hairline;
  final controlOutline = colors.inkTertiary;
  final primaryButton = colors.primary;
  final onPrimary = colors.onPrimary;

  final scheme = ColorScheme(
    brightness: brightness,
    primary: primaryButton,
    onPrimary: onPrimary,
    secondary: colors.informationAccent,
    onSecondary: colors.canvas,
    tertiary: colors.ok,
    onTertiary: ground,
    error: colors.danger,
    onError: dark ? colors.canvas : colors.surface,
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
        bodyLarge: type.body.copyWith(color: body),
        bodyMedium: type.body.copyWith(color: body),
        bodySmall: type.callout.copyWith(color: secondary),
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
        textStyle: type.headline,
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
        textStyle: type.textLink,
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
      ? VaultColors.dark.inkSecondary
      : VaultColors.light.inkSecondary;
  Color get mutedIcon => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.inkTertiary
      : VaultColors.light.inkTertiary;
  Color get positiveMark => Theme.of(this).colorScheme.tertiary;

  /// Positive reading text on the selected theme's ground and card surfaces.
  Color get positiveText => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.ok
      : VaultColors.light.ok;
  Color get plumForeground => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.dangerInk
      : VaultColors.light.dangerInk;
  Color get warningMark => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.warnInk
      : VaultColors.light.warnInk;

  /// The plate under QR modules: white in light mode, a step below in dark.
  Color get qrPlate => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.qrPlate
      : VaultColors.light.qrPlate;

  /// The crimson seal: hold-to-sign progress and the Signed locally seal only.
  Color get seal => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.informationAccent
      : VaultColors.light.accent;
  Color get onSeal => Theme.of(this).brightness == Brightness.dark
      ? VaultColors.dark.canvas
      : VaultColors.light.canvas;
}
