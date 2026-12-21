// Adapted from the Vizor Vault 2026-11-30 prototype, lib/core/theme/tokens.dart.
// Source SHA-256: 10f411c320318a0052eb9b251b1e9ad595f004759ba98d00b07d570cf652fd1d.
import 'package:material_ui/material_ui.dart';

import 'vizor_palette.dart';

/// Colour roles for Vizor Vault, built on the Vizor Wallet palette so the two
/// apps read as one family.
///
/// Neutral first: near-black ink on white in light mode, white on graphite in
/// dark. Colour carries meaning only — green for offline / ready, amber for
/// attention, plum for danger — and Vizor crimson is the brand accent, seen
/// when a primary button is pressed and on the Vault mark.
@immutable
class VaultColors {
  const VaultColors({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceSunken,
    required this.surfacePressed,
    required this.ink,
    required this.inkSecondary,
    required this.inkTertiary,
    required this.hairline,
    required this.darkCard,
    required this.onDarkCard,
    required this.primary,
    required this.primaryPressed,
    required this.onPrimary,
    required this.onPrimaryPressed,
    required this.accent,
    required this.accentInk,
    required this.accentSoft,
    required this.ok,
    required this.okSoft,
    required this.warn,
    required this.warnInk,
    required this.onWarn,
    required this.warnSoft,
    required this.danger,
    required this.dangerSoft,
    required this.dangerWash,
    required this.dangerDim,
    required this.dangerGlint,
    required this.dangerInk,
    required this.informationAccent,
    required this.qrPlate,
  });

  final Brightness brightness;

  /// The page: light grey in light mode, so white cards lift off it.
  final Color canvas;

  /// The primary surface, on the page: cards, lists, fields, shortcuts.
  /// White in light mode, where it also wears [VaultShadows.raised]; a step
  /// lighter than the page in dark mode. See `raisedSurface`.
  ///
  /// Vizor Wallet has these two the other way round in light mode (a white
  /// page with grey cards). Vault's pages are grey with white, lifted cards
  /// throughout (decided 2026-11-27).
  final Color surface;

  /// The secondary surface: what sits inside a card or stays in the
  /// background. Icon wells, an address block, secondary buttons, info notes
  /// (Vizor Wallet `background.raised`).
  final Color surfaceSunken;

  /// Fill shown the instant a surface is pressed (Vizor Wallet `state.pressed`).
  final Color surfacePressed;

  /// Titles and key values (Vizor Wallet `text.accent`).
  final Color ink;

  /// Supporting copy (Vizor Wallet `text.secondary`).
  final Color inkSecondary;

  /// Numbers, hints, idle outlines (Vizor Wallet `text.muted`).
  final Color inkTertiary;

  /// Row separators and tracks (Vizor Wallet `border.subtle`).
  final Color hairline;

  /// The dark card that holds the most valuable thing on a screen, and the
  /// text on it (Vizor Wallet `background.homeCard` / `text.homeCard`, as on the
  /// wallet's home balance and seed phrase cards). Dark in both themes. In
  /// dark mode Vizor Wallet's value is the page colour, so Vault uses a step a
  /// little lighter than the light-mode card to lift it off the page.
  final Color darkCard;
  final Color onDarkCard;

  /// Primary action fill, its pressed state and its label
  /// (Vizor Wallet `button.primary`).
  final Color primary;
  final Color primaryPressed;
  final Color onPrimary;

  /// The label on a pressed primary action: the press turns it crimson, and
  /// on crimson the label reads light in both themes.
  final Color onPrimaryPressed;

  /// Vizor crimson, for marks and symbols: the logo, the shield, a feature
  /// icon. Nearly the same colour in both themes.
  final Color accent;

  /// Crimson text on a page surface. The same as [accent] in light mode; in
  /// dark mode a lighter step, because [accent] there is strong enough for
  /// a symbol but not for small text.
  final Color accentInk;
  final Color accentSoft;

  final Color ok;
  final Color okSoft;

  /// The warning fill: marks, dots and filled panels. Too light for text on
  /// a page and for white on top; see [warnInk] and [onWarn].
  final Color warn;

  /// Warning-coloured text and thin symbols on a page surface.
  final Color warnInk;

  /// What is drawn on a [warn] fill: dark in both themes.
  final Color onWarn;

  /// The tint behind a quiet warning.
  final Color warnSoft;
  final Color danger;
  final Color dangerSoft;

  /// Plum laid thinly over a surface it sits on, to tint it without
  /// changing how deep it lies: the track of a slide that removes something.
  /// Translucent; blend it over the surface.
  final Color dangerWash;

  /// Danger-coloured words at rest under a shimmer, and [dangerGlint], the
  /// strongest plum, which passes through them: deep in light mode, pale in
  /// dark. As far apart as dimmed ink and full ink are on a plain slide.
  final Color dangerDim;
  final Color dangerGlint;

  /// Operational destructive text retained at its existing reading contrast.
  /// App-specific; separate from the prototype's danger marks and slide ink.
  final Color dangerInk;

  /// The existing tint of one-time address information badges.
  /// App-specific; the prototype's brand accent keeps its own role.
  final Color informationAccent;

  /// The plate under QR modules and their quiet zone: white in light mode and
  /// a step below white in dark mode, so the plate doesn't glare on a dark page.
  final Color qrPlate;

  /// Existing operational button finishes, retained without changing their
  /// states. These app-specific values are not prototype palette roles.
  static const destructiveButtonFill = Color(0xFF772E89);
  static const destructiveButtonPressedFill = Color(0xFF5E2673);
  static const onDestructiveButton = Color(0xFFE6C5EC);
  static const destructiveFocus = Color(0xFF9338A7);

  /// Existing verifying-camera mask. Keep its exact alpha; this operational
  /// scrim is distinct from the prototype's normal camera dimming.
  // Fixed artwork and overlay colors, independent of the page brightness.
  static const lockShackle = Color(0xFF929596);
  static const lockBody = Color(0xFF202222);
  static const lockEdge = Color(0xFF414444);
  static const focusOutline = VizorNeutral.p500;
  static const iosKeyboardAction = Color(0xff0088ff);
  static const scanBackdrop = Color(0x33141818);
  static const viewfinderShadow = Color(0x8C000000);
  static const viewfinderShade = Color(0x59000000);
  static const cameraTrack = Color(0x66FFFFFF);
  static const cameraInk = Colors.white;
  static const cameraVerifyingScrim = Color(0xB3000000);

  bool get isDark => brightness == Brightness.dark;

  static VaultColors forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static const light = VaultColors(
    brightness: Brightness.light,
    canvas: VizorNeutral.p50Light,
    surface: VizorNeutral.p0Light,
    surfaceSunken: VizorNeutral.p100Light,
    surfacePressed: VizorNeutral.p150Light,
    ink: VizorNeutral.p900Light,
    inkSecondary: VizorNeutral.p600Light,
    inkTertiary: VizorNeutral.p500,
    hairline: VizorNeutral.p150Light,
    darkCard: VizorNeutral.p800Light,
    onDarkCard: VizorNeutral.p0Light,
    primary: VizorNeutral.p800Light,
    primaryPressed: VizorCrimson.p400Light,
    onPrimary: VizorNeutral.p100Light,
    onPrimaryPressed: VizorNeutral.p50Light,
    accent: VizorCrimson.p300Light,
    accentInk: VizorCrimson.p300Light,
    accentSoft: VizorCrimson.p0Light,
    ok: VizorGreen.p600Light,
    okSoft: VizorGreen.p300Alpha15Light,
    warn: VaultAmber.fillLight,
    warnInk: VaultAmber.inkLight,
    onWarn: VizorNeutral.p900Light,
    warnSoft: VaultAmber.softLight,
    danger: VizorPlum.p300Light,
    dangerSoft: VizorPlum.p0Light,
    dangerWash: VizorPlum.p400Alpha15Light,
    dangerDim: VizorPlum.p200Light,
    dangerGlint: VizorPlum.p800Light,
    dangerInk: destructiveButtonFill,
    informationAccent: VizorCrimson.p300Light,
    qrPlate: VizorNeutral.p0Light,
  );

  static const dark = VaultColors(
    brightness: Brightness.dark,
    canvas: VizorNeutral.p50Dark,
    surface: VizorNeutral.p100Dark,
    surfaceSunken: VizorNeutral.p150Dark,
    surfacePressed: VizorNeutral.p200Dark,
    ink: VizorNeutral.p900Dark,
    inkSecondary: VizorNeutral.p600Dark,
    inkTertiary: VizorNeutral.p500,
    hairline: VizorNeutral.p150Dark,
    darkCard: VizorNeutral.p200Dark,
    onDarkCard: VizorNeutral.p800Dark,
    primary: VizorNeutral.p800Dark,
    primaryPressed: VizorCrimson.p300Dark,
    onPrimary: VizorNeutral.p50Dark,
    onPrimaryPressed: VizorNeutral.p800Dark,
    accent: VizorCrimson.accentOnDark,
    // Vizor Wallet's dark `text.brandCrimson`: light enough to read on graphite.
    accentInk: VizorCrimson.p700Dark,
    accentSoft: VizorCrimson.p100Dark,
    ok: VizorGreen.p400Dark,
    okSoft: VizorGreen.p300Alpha15Dark,
    warn: VaultAmber.fillDark,
    warnInk: VaultAmber.inkDark,
    onWarn: VizorNeutral.p900Light,
    warnSoft: VaultAmber.softDark,
    danger: VizorPlum.p600Dark,
    dangerSoft: VizorPlum.p50Dark,
    dangerWash: VizorPlum.p400Alpha25Dark,
    dangerDim: VizorPlum.p600Dark,
    dangerGlint: VizorPlum.p900Dark,
    dangerInk: Color(0xFFC48AD4),
    informationAccent: Color(0xFFD9718F),
    qrPlate: VizorNeutral.p100Light,
  );
}

/// Spacing scale (8pt grid with a 4pt half-step).
abstract final class VaultSpace {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 32;
  static const double xxl = 48;

  /// Horizontal page margin.
  static const double page = 24;
}

/// Elevation. One shadow for every raised surface, light mode only.
abstract final class VaultShadows {
  /// Vizor Wallet's "Shadow Surface": four soft layers.
  static const surface = [
    BoxShadow(color: Color(0x0D141818), blurRadius: 1),
    BoxShadow(color: Color(0x0D141818), offset: Offset(0, 2), blurRadius: 4),
    BoxShadow(color: Color(0x0D141818), offset: Offset(0, 1), blurRadius: 2),
    BoxShadow(color: Color(0x0D141818), blurRadius: 1),
  ];

  /// The shadow the primary surface wears: none in dark mode, where the
  /// lighter fill does the lifting.
  static List<BoxShadow>? raised(VaultColors colors) =>
      colors.isDark ? null : surface;
}

/// Stroke widths.
abstract final class VaultStroke {
  /// The outline a card or field shows for its state (focused, selected,
  /// right, wrong). One width everywhere in setup, so state reads the same
  /// on every screen.
  static const double outline = 3;
}

/// Corner radii. Cards and buttons use continuous (superellipse) corners.
abstract final class VaultRadius {
  /// Cards: the primary surface, wherever it is.
  static const double card = 24;
  static const double row = 16;
  static const double chip = 10;
  static const double cameraQr = card;
  static const double pill = 999;
  static const double approval = 28;
}
