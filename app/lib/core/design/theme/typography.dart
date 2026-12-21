// Adapted from the Vizor Vault 2026-11-30 prototype, lib/core/theme/typography.dart.
// Source SHA-256: fe75273a9567857f7bea9e7957b08e860b09ed3712aba5d71b6c5ebf66360cf2.
import 'package:material_ui/material_ui.dart';

/// Type scale. Uses the platform's system face (SF Pro on iOS, Roboto on
/// Android). Tracking tightens as size grows; leading loosens as size shrinks.
///
/// The display roles alone are set in [serifFamily], Vizor Wallet's accent
/// serif: the same on every platform, and kept for the few places that are
/// the brand speaking or the one figure a page is about.
@immutable
class VaultType {
  const VaultType._({
    required this.displayLarge,
    required this.display,
    required this.displaySmall,
    required this.title,
    required this.title2,
    required this.titleSmall,
    required this.headline,
    required this.lead,
    required this.body,
    required this.callout,
    required this.footnote,
    required this.caption,
    required this.word,
    required this.keypad,
  });

  /// The smallest text in the app (user request, 2026-11-26).
  static const double minSize = 16;

  // Fixed operational roles shared with the theme and layout measurements.
  static const uiFamily = 'Geist';
  static const valueFamily = 'Geist Mono';
  static const badge = TextStyle(
    fontSize: 12,
    height: 1.3,
    fontWeight: FontWeight.w500,
  );
  static const sheetBody = TextStyle(fontSize: 16, height: 22 / 16);
  static const scanStatus = TextStyle(
    fontFamily: uiFamily,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 22 / 16,
    letterSpacing: 0,
  );
  static const scanGuidance = TextStyle(
    fontFamily: uiFamily,
    fontSize: 16,
    fontWeight: FontWeight.w500,
    height: 22 / 16,
  );
  static const permissionTitle = TextStyle(
    fontSize: 24,
    height: 32 / 24,
    fontWeight: FontWeight.w600,
  );
  static const permissionMessage = TextStyle(fontSize: 16, height: 24 / 16);
  static const reviewCode = TextStyle(
    fontFamily: 'Menlo',
    fontFamilyFallback: ['Courier', 'monospace'],
    fontSize: 17,
    height: 24 / 17,
    fontWeight: FontWeight.w700,
    letterSpacing: .2,
  );
  static const brand = TextStyle(
    fontFamily: serifFamily,
    fontSize: 56,
    fontWeight: FontWeight.w500,
    fontFeatures: serifFigures,
    height: 1.08,
  );
  static const task = TextStyle(
    fontFamily: serifFamily,
    fontSize: 24,
    fontWeight: FontWeight.w500,
    fontFeatures: serifFigures,
    height: 28 / 24,
    letterSpacing: -.4,
  );
  static const amount = TextStyle(
    fontFamily: serifFamily,
    fontSize: 32,
    fontWeight: FontWeight.w500,
    fontFeatures: serifFigures,
    height: 38 / 32,
  );
  static const value = TextStyle(
    fontFamily: valueFamily,
    fontSize: 13,
    height: 1.6,
  );

  /// Centered short-status titles; review titles use the task role.
  static const status = TextStyle(
    fontFamily: serifFamily,
    fontSize: 28,
    fontWeight: FontWeight.w500,
    fontFeatures: serifFigures,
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

  /// Every role, for checks.
  List<TextStyle> get all => [
    displayLarge,
    display,
    displaySmall,
    title,
    title2,
    titleSmall,
    headline,
    lead,
    body,
    callout,
    footnote,
    caption,
    word,
    keypad,
  ];

  /// Young Serif, Vizor Wallet's accent serif. One weight is bundled:
  /// Medium (500). Asking for a heavier one would have it faked.
  static const String serifFamily = 'Young Serif';
  static const FontWeight serifWeight = FontWeight.w500;

  /// Young Serif's own numerals are old-style (3, 4, 5, 7 and 9 hang below
  /// the line). Amounts need figures that stand level, as Vizor Wallet sets
  /// them.
  static const List<FontFeature> serifFigures = [FontFeature.liningFigures()];

  /// The app's name on Welcome: the serif at its largest.
  final TextStyle displayLarge;

  /// Brand moments (How it works), and the figure a review is about. In the
  /// serif.
  final TextStyle display;

  /// A screen title that is a brand moment (Connect Vizor Wallet): the
  /// serif at the size of a screen title.
  final TextStyle displaySmall;

  /// Screen titles.
  final TextStyle title;

  /// Result headlines and card titles.
  final TextStyle title2;

  /// A quiet title over a figure that is the real heading (a review's
  /// amount): it names the screen and stays out of the way.
  final TextStyle titleSmall;
  final TextStyle headline;

  /// The one line under a brand moment's title (welcome): larger than body
  /// text, and as light.
  final TextStyle lead;
  final TextStyle body;
  final TextStyle callout;

  TextStyle get textLink => callout.copyWith(fontWeight: FontWeight.w600);
  final TextStyle footnote;
  final TextStyle caption;

  /// Recovery words: medium weight, generous size, easy to copy by hand.
  final TextStyle word;
  final TextStyle keypad;

  factory VaultType.forPlatform(TargetPlatform platform) {
    final apple =
        platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
    final displayFamily = apple ? 'CupertinoSystemDisplay' : 'Roboto';
    final textFamily = apple ? 'CupertinoSystemText' : 'Roboto';
    const tabular = [FontFeature.tabularFigures()];

    return VaultType._(
      displayLarge: const TextStyle(
        fontFamily: serifFamily,
        fontSize: 48,
        height: 52 / 48,
        fontWeight: serifWeight,
        letterSpacing: -1,
        fontFeatures: serifFigures,
      ),
      display: const TextStyle(
        fontFamily: serifFamily,
        fontSize: 36,
        height: 40 / 36,
        fontWeight: serifWeight,
        letterSpacing: -0.7,
        fontFeatures: serifFigures,
      ),
      displaySmall: const TextStyle(
        fontFamily: serifFamily,
        fontSize: 30,
        height: 36 / 30,
        fontWeight: serifWeight,
        letterSpacing: -0.45,
        fontFeatures: serifFigures,
      ),
      title: TextStyle(
        fontFamily: displayFamily,
        fontSize: 30,
        height: 36 / 30,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
      ),
      title2: TextStyle(
        fontFamily: displayFamily,
        fontSize: 22,
        height: 28 / 22,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.35,
      ),
      titleSmall: TextStyle(
        fontFamily: textFamily,
        fontSize: 18,
        height: 24 / 18,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.4,
      ),
      headline: TextStyle(
        fontFamily: textFamily,
        fontSize: 17,
        height: 22 / 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.41,
      ),
      lead: TextStyle(
        fontFamily: displayFamily,
        fontSize: 20,
        height: 26 / 20,
        fontWeight: FontWeight.w400,
        letterSpacing: -0.3,
      ),
      body: TextStyle(
        fontFamily: textFamily,
        fontSize: 17,
        height: 24 / 17,
        fontWeight: FontWeight.w400,
        letterSpacing: -0.41,
      ),
      // Nothing in the app is set smaller than 16pt (user request,
      // 2026-11-26): the three small roles share that size and differ by
      // weight and colour.
      callout: TextStyle(
        fontFamily: textFamily,
        fontSize: VaultType.minSize,
        height: 22 / 16,
        fontWeight: FontWeight.w400,
        letterSpacing: -0.31,
      ),
      footnote: TextStyle(
        fontFamily: textFamily,
        fontSize: VaultType.minSize,
        height: 21 / 16,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.31,
        fontFeatures: tabular,
      ),
      caption: TextStyle(
        fontFamily: textFamily,
        fontSize: VaultType.minSize,
        height: 21 / 16,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.31,
        fontFeatures: tabular,
      ),
      word: TextStyle(
        fontFamily: textFamily,
        fontSize: 17,
        height: 22 / 17,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.2,
      ),
      keypad: TextStyle(
        fontFamily: displayFamily,
        fontSize: 28,
        height: 1,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        fontFeatures: tabular,
      ),
    );
  }
}
