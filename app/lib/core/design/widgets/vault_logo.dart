// Vizor Vault 2026-11-30 prototype, lib/core/widgets/vault_logo.dart.
// Source SHA-256: 8882d66e2e1ab835f5e1be6c5462a165001ca102ea8a352917f03e6e3ac1ca21.
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/vizor_palette.dart';
import 'liquid_metal.dart';

/// The sizes the logo and the app icons come in. Pick one; don't size the
/// logo by hand.
enum LogoSize {
  /// 16pt: beside a line of text.
  s(16),

  /// 24pt: in a row or a chip.
  sm(24),

  /// 32pt.
  m(32),

  /// 40pt: above a screen's title.
  lm(40),

  /// 56pt: an app icon in a heading.
  l(56),

  /// 80pt: the hero of a screen.
  xl(80);

  const LogoSize(this.points);
  final double points;
}

/// The Vizor Vault logo: the padlock mark, in one colour.
///
/// The mark is drawn in its own square, as the designer's file has it
/// (`logo.svg`, 90 units a side), so its margins are part of it. On top of
/// that it keeps clear space around itself, a quarter of its size on every
/// side, so nothing a layout puts next to it can crowd it. Turn [clearSpace]
/// off only where something else keeps that room, as inside the app icon.
class VaultLogo extends StatelessWidget {
  const VaultLogo({
    super.key,
    this.size = LogoSize.m,
    this.color,
    this.gradient = false,
    this.clearSpace = true,
  });

  final LogoSize size;

  /// The mark's colour: the ink unless set.
  final Color? color;

  /// Draw the mark in the app icon's crimson gradient in place of [color]:
  /// for where the logo is the picture, not a label.
  final bool gradient;

  final bool clearSpace;

  /// Clear space, as a share of the logo's size.
  static const double clearSpaceShare = 0.25;

  @override
  Widget build(BuildContext context) {
    final points = size.points;
    final mark = CustomPaint(
      size: Size.square(points),
      painter: _MarkPainter(
        color: color ?? context.colors.ink,
        gradient: gradient,
      ),
    );
    return Semantics(
      image: true,
      label: 'Vizor Vault',
      child: clearSpace
          ? Padding(
              padding: EdgeInsets.all(points * clearSpaceShare),
              child: mark,
            )
          : mark,
    );
  }
}

/// The Vizor Vault mark cast in liquid metal: Welcome's picture.
///
/// The metal is Vizor Wallet's shader ([LiquidMetal]), run over the mark's
/// shape. The shape is baked ahead of time into [texture] by
/// `tool/liquid_metal/bake_test.dart`, so it is there with the first frames
/// of the screen; a test checks the texture still matches the mark. It moves
/// slowly without end, and stands still under Reduce Motion.
///
/// The metal runs from nearly black to nearly white, and the page is one or
/// the other, so whichever end matches the page is pulled away from it: on a
/// dark page the darkest reflections are lifted to a dark steel, on a light
/// page the brightest are shaded to a pale one. A part of the mark would
/// otherwise vanish whenever such a reflection passed over it; this way the
/// whole mark can be read at every moment.
///
/// The mark keeps its own margins inside the square, as [VaultLogo] does, so
/// the picture it makes is about three fifths of [size] wide.
class VaultLogoMetal extends StatelessWidget {
  const VaultLogoMetal({super.key, this.size = heroSize});

  /// The side of the square the mark is drawn in.
  final double size;

  /// The size on Welcome, where there is room: three times the largest
  /// [LogoSize].
  static const double heroSize = 240;

  /// The size over every PIN and password screen (setting a PIN, unlocking,
  /// confirming), and of the Face ID symbol in its place.
  static const double promptSize = 56;

  /// The mark's shape, ready for the shader (red: distance from the edge,
  /// green: the shape).
  static const String texture = 'assets/brand/vault_mark_metal.png';

  @override
  Widget build(BuildContext context) =>
      MetalShape(texture: texture, size: size, label: 'Vizor Vault');
}

/// A shape in liquid metal: [texture], baked by
/// `tool/liquid_metal/bake_test.dart`, run through Vizor Wallet's shader in
/// a square of [size], and toned a little towards the page so it sits on it
/// rather than glaring.
class MetalShape extends StatelessWidget {
  const MetalShape({
    super.key,
    required this.texture,
    required this.size,
    required this.label,
  });

  final String texture;
  final double size;

  /// What it is, for screen readers.
  final String label;

  /// How far the tones nearest the page are moved away from it, 0 to 1.
  static const double _lift = 0.12;

  /// For a dark page: every colour moved [_lift] of the way to white. What
  /// is clear stays clear.
  static const ColorFilter _lifted = ColorFilter.matrix(<double>[
    1 - _lift, 0, 0, 0, _lift * 255, //
    0, 1 - _lift, 0, 0, _lift * 255, //
    0, 0, 1 - _lift, 0, _lift * 255, //
    0, 0, 0, 1, 0, //
  ]);

  /// For a light page: every colour moved [_lift] of the way to black.
  static const ColorFilter _shaded = ColorFilter.matrix(<double>[
    1 - _lift, 0, 0, 0, 0, //
    0, 1 - _lift, 0, 0, 0, //
    0, 0, 1 - _lift, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: label,
      child: SizedBox.square(
        dimension: size,
        child: ExcludeSemantics(
          child: ColorFiltered(
            // The theme's brightness is the page's (and there is always one,
            // even where no theme was set).
            colorFilter: Theme.of(context).brightness == Brightness.dark
                ? _lifted
                : _shaded,
            // Softness and scale as Vizor Wallet sets them for a shape on a
            // page: soft bands, the shape filling its box.
            child: LiquidMetal(
              placeholder: CustomPaint(
                painter: _MarkPainter(
                  color: context.colors.inkSecondary,
                  gradient: false,
                ),
              ),
              image: AssetImage(texture),
              softness: 1,
              scale: 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Vizor Vault's app icon: the mark in its crimson gradient on a dark tile.
/// Drawn, not loaded, so it is sharp at every size.
class VaultAppIcon extends StatelessWidget {
  const VaultAppIcon({super.key, this.size = LogoSize.l});

  final LogoSize size;

  @override
  Widget build(BuildContext context) {
    final points = size.points;
    return Semantics(
      image: true,
      label: 'Vizor Vault',
      child: Container(
        width: points,
        height: points,
        decoration: ShapeDecoration(
          color: BrandArtwork.vaultIconTile,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(points * _AppIcon.corner),
          ),
        ),
        // The mark's square takes 90 of the icon's 110 units.
        alignment: Alignment.center,
        child: CustomPaint(
          size: Size.square(points * 90 / 110),
          painter: const _MarkPainter(
            color: BrandArtwork.vaultMarkTop,
            gradient: true,
          ),
        ),
      ),
    );
  }
}

/// Vizor Wallet's app icon: its helmet on crimson, as on the home screen of
/// the phone that runs it.
class WalletAppIcon extends StatelessWidget {
  const WalletAppIcon({super.key, this.size = LogoSize.l});

  final LogoSize size;

  @override
  Widget build(BuildContext context) {
    final points = size.points;
    return Semantics(
      image: true,
      label: 'Vizor Wallet',
      child: Container(
        width: points,
        height: points,
        clipBehavior: Clip.antiAlias,
        decoration: ShapeDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [BrandArtwork.walletIconTop, BrandArtwork.walletIconBottom],
          ),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(points * _AppIcon.corner),
          ),
        ),
        child: Image.asset(
          'assets/brand/vizor_wallet_helmet.png',
          width: points,
          height: points,
          filterQuality: FilterQuality.medium,
          excludeFromSemantics: true,
        ),
      ),
    );
  }
}

/// A symbol on a tile the shape and size of an app icon: for something that
/// stands in a line with the two apps but is not one of them, such as the QR
/// codes that link them. Dark in both themes, as an app icon is.
class SymbolTile extends StatelessWidget {
  const SymbolTile({super.key, required this.icon, this.size = LogoSize.l});

  final IconData icon;
  final LogoSize size;

  /// The symbol's share of the tile's side.
  static const double symbol = 0.6;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final points = size.points;
    return Container(
      width: points,
      height: points,
      decoration: ShapeDecoration(
        color: c.darkCard,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(points * _AppIcon.corner),
        ),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: points * symbol, color: c.onDarkCard),
    );
  }
}

/// The Vizor shield: the family's mark, the helmet on its crimson shield.
/// A signature at the foot of Welcome, saying whose app this is.
///
/// A picture, not drawn (`assets/brand/vizor_shield.png`, 240 px, from the
/// designer's `vizor-shield.png`), so keep it at or under 80pt.
class VizorShield extends StatelessWidget {
  const VizorShield({super.key, this.size = LogoSize.m});

  final LogoSize size;

  @override
  Widget build(BuildContext context) {
    final points = size.points;
    // The logo above it already names the app; this adds no words.
    return Image.asset(
      'assets/brand/vizor_shield.png',
      width: points,
      height: points,
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true,
    );
  }
}

abstract final class _AppIcon {
  /// Corner radius as a share of the icon's side (32 in 110).
  static const double corner = 32 / 110;
}

/// The mark's outline, for whatever draws it: the logo, the app icon, and
/// the tool that bakes the liquid metal texture.
abstract final class VaultMark {
  /// The side of the square the mark is drawn in.
  static const double box = 90;

  /// The mark, from the designer's `logo.svg`: a shackle over two plates.
  static final Path path = Path()
    ..moveTo(72.6125, 63.4934)
    ..cubicTo(72.6125, 68.0089, 69.8468, 72.0718, 65.6234, 73.7614)
    ..lineTo(45, 82.0124)
    ..lineTo(24.3766, 73.7614)
    ..cubicTo(20.1533, 72.0718, 17.3875, 68.0089, 17.3875, 63.4934)
    ..lineTo(17.3875, 56.46)
    ..lineTo(45, 67.5067)
    ..lineTo(72.6125, 56.46)
    ..lineTo(72.6125, 63.4934)
    ..close()
    ..moveTo(72.6125, 50.6224)
    ..lineTo(45, 61.6691)
    ..lineTo(17.3875, 50.6224)
    ..lineTo(17.3875, 36.1167)
    ..lineTo(45, 47.1635)
    ..lineTo(72.6125, 36.1167)
    ..lineTo(72.6125, 50.6224)
    ..close()
    ..moveTo(45.921, 7.3999)
    ..cubicTo(55.5791, 7.3999, 63.4084, 14.8787, 63.4087, 24.1044)
    ..lineTo(63.4087, 34.7776)
    ..lineTo(56.608, 34.7776)
    ..lineTo(56.608, 24.1044)
    ..cubicTo(56.6077, 18.4666, 51.8231, 13.8967, 45.921, 13.8967)
    ..cubicTo(40.0189, 13.8967, 35.2343, 18.4666, 35.234, 24.1044)
    ..lineTo(35.234, 34.7776)
    ..lineTo(28.4333, 34.7776)
    ..lineTo(28.4333, 24.1044)
    ..cubicTo(28.4336, 14.8787, 36.2629, 7.39992, 45.921, 7.3999)
    ..close();
}

/// Paints the mark into a square of any size.
class _MarkPainter extends CustomPainter {
  const _MarkPainter({required this.color, required this.gradient});

  final Color color;
  final bool gradient;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / VaultMark.box;
    canvas
      ..save()
      ..scale(scale);
    final paint = Paint()..isAntiAlias = true;
    if (gradient) {
      // Top to bottom over the mark's own height, as in the app icon.
      paint.shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [BrandArtwork.vaultMarkTop, BrandArtwork.vaultMarkBottom],
      ).createShader(const Rect.fromLTRB(0, 16.5, VaultMark.box, 72.2));
    } else {
      paint.color = color;
    }
    canvas
      ..drawPath(VaultMark.path, paint)
      ..restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.color != color || old.gradient != gradient;
}
