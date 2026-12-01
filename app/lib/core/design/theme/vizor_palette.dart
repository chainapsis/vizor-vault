// Adapted from the Vizor Vault 2026-11-30 prototype, lib/core/theme/vizor_palette.dart.
// Source SHA-256: c60cad1e63f6960617d24dd43d361ba5c2fff629dc7a5c1719110df43d51ae3e.
import 'package:material_ui/material_ui.dart';

/// Colour primitives from the Vizor Wallet design system
/// (chainapsis/vizor-wallet, `lib/src/core/theme/primitives.dart`).
///
/// Only the steps Vault uses are copied, with the same names, so a value can
/// be traced back to Vizor Wallet. Widgets never read these directly: they go
/// through the semantic roles in [VaultColors].
abstract final class VizorNeutral {
  static const p0Dark = Color(0xFF141818);
  static const p0Light = Color(0xFFFFFFFF);
  static const p50Dark = Color(0xFF1B1F1F);
  static const p50Light = Color(0xFFF7F7F7);
  static const p100Dark = Color(0xFF232828);
  static const p100Light = Color(0xFFEBEBEB);
  static const p150Dark = Color(0xFF2D3232);
  static const p150Light = Color(0xFFE1E1E1);
  static const p200Dark = Color(0xFF393E3E);
  static const p200Light = Color(0xFFD4D4D4);
  static const p500 = Color(0xFF858686);
  static const p600Dark = Color(0xFFA3A4A4);
  static const p600Light = Color(0xFF626767);
  static const p800Dark = Color(0xFFF7F7F7);
  static const p800Light = Color(0xFF2E3232);
  static const p900Dark = Color(0xFFFFFFFF);
  static const p900Light = Color(0xFF141818);
}

/// Brand crimson.
abstract final class VizorCrimson {
  static const p0Light = Color(0xFFF6EBEF);
  static const p100Dark = Color(0xFF32111D);
  static const p300Dark = Color(0xFF862D4E);
  static const p300Light = Color(0xFFA83861);
  static const p400Dark = Color(0xFFA83861);
  static const p400Light = Color(0xFF862D4E);
  static const p700Dark = Color(0xFFCF92A8);

  /// Vault's own, not a step of Vizor Wallet's ladder: the light accent
  /// ([p300Light]) with its hue and saturation kept and one step more light,
  /// so on graphite it reads as the same crimson and still holds 3:1. The
  /// ladder's own dark steps fade towards pink as they lighten (decided
  /// 2026-11-27: "dark mode crimson shouldn't be that faded").
  static const accentOnDark = Color(0xFFC4476F);
}

/// Destructive and validation errors.
abstract final class VizorPlum {
  static const p0Light = Color(0xFFF6ECF9);
  static const p50Dark = Color(0xFF2F133A);
  static const p200Light = Color(0xFFB85BC8);
  static const p300Light = Color(0xFFAB40BF);
  static const p600Dark = Color(0xFFC06ECE);
  static const p800Light = Color(0xFF2F133A);
  static const p900Dark = Color(0xFFF6ECF9);

  /// Plum laid thinly over a surface (Vizor Wallet's destructive alpha
  /// backgrounds).
  static const p400Alpha15Light = Color(0x269338A7);
  static const p400Alpha25Dark = Color(0x40AB40BF);
}

/// Warnings: a soft amber yellow. Vault's own, not from Vizor Wallet.
///
/// Vizor Wallet's gold ladder is a muted brown-gold. Here a warning has to be
/// seen at a glance and never mistaken for the crimson accent, so Vault
/// keeps its own three steps (decided 2026-11-27): a warm yellow, clearly
/// yellow but not loud. It is too light to carry white or to be read as text
/// on a page, hence a fill, an ink and a soft tint, each for one job.
abstract final class VaultAmber {
  /// The warning itself: marks, dots and filled panels. Dark content goes on
  /// top of it (about 10:1), never white.
  static const fillLight = Color(0xFFEDB54A);
  static const fillDark = Color(0xFFF0BF5E);

  /// Warning-coloured text and thin symbols on a page surface: deep enough
  /// to read on white, on grey and on the soft tint (over 5:1).
  static const inkLight = Color(0xFF845B15);
  static const inkDark = Color(0xFFEFC66E);

  /// The tint behind a quiet warning.
  static const softLight = Color(0xFFFBF1D6);
  static const softDark = Color(0xFF3A2E12);
}

/// Positive states (offline, ready, done).
abstract final class VizorGreen {
  static const p400Dark = Color(0xFF3BD38B);
  static const p600Light = Color(0xFF007F49);
  static const p300Alpha15Dark = Color(0x260DC87D);
  static const p300Alpha15Light = Color(0x263BD38B);
}

/// The colours of the two app icons, shown in the app as pictures of
/// themselves. Artwork, not roles: nothing else may use them.
abstract final class BrandArtwork {
  /// Vizor Vault's icon: the tile, and the mark's gradient from top to bottom.
  static const vaultIconTile = Color(0xFF151515);
  static const vaultMarkTop = Color(0xFFEE568D);
  static const vaultMarkBottom = Color(0xFFB90A4A);

  /// Vizor Wallet's icon: the tile's gradient (its Icon Composer file,
  /// `ios/Runner/AppIcon.icon`, light appearance).
  static const walletIconTop = Color(0xFFD84862);
  static const walletIconBottom = Color(0xFFA8384C);
}

/// The tones of the slide button's knob (`MetalKnob`): the disc inside its
/// ring of liquid metal. A finish, not roles: nothing else may use these.
abstract final class BrandMetal {
  /// The disc inside the liquid metal ring: a soft black that falls from a
  /// lighter top to a darker bottom, as a face lit from above does. Lighter
  /// in light mode, where it sits on a pale track; deeper in dark mode. The
  /// arrow on it keeps the same hold on the eye in both.
  static const discTopLight = Color(0xFF4F4F5D);
  static const discBottomLight = Color(0xFF282831);
  static const discGlyphLight = Color(0xFFA4A4AE);
  static const discTopDark = Color(0xFF303030);
  static const discBottomDark = Color(0xFF171717);
  static const discGlyphDark = Color(0xFF8E8E8E);

  /// The same disc on a slide that removes something: tinted plum, the
  /// colour of danger, so the knob says what the slide does before it moves.
  static const discDangerTopLight = Color(0xFF753C80);
  static const discDangerBottomLight = Color(0xFF3B1B41);
  static const discDangerTopDark = Color(0xFF44204B);
  static const discDangerBottomDark = Color(0xFF210E25);
  static const discDangerGlyph = Color(0xFFB897BE);

  /// Burnt into the ring of that slide, so the metal takes the plum too.
  static const ringDangerTint = Color(0xFFE6BDEF);

  /// What a finger on the disc lays over it: black has nowhere darker to go,
  /// so a held disc lifts.
  static const discHeld = Color(0x1FFFFFFF);
}
