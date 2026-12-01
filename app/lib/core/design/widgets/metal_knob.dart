// Vizor Vault 2026-11-30 prototype, lib/core/widgets/metal_knob.dart.
// Source SHA-256: 1779d05e34729c61225325abb822a1446285044d4ec0d3613acbcaac88080b6b.
import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/vault_icons.dart';
import '../theme/vizor_palette.dart';
import 'liquid_metal.dart';
import '../motion/swap.dart';

/// The slide button's knob: a soft black disc inside a ring of liquid metal,
/// which moves. It carries an arrow, and a tick once the slide has landed.
///
/// [pressed] while a finger holds it: the disc lifts, as a held button does.
/// [destructive] on a slide that removes something: disc, arrow and ring are
/// tinted plum.
class MetalKnob extends StatelessWidget {
  const MetalKnob({
    super.key,
    required this.size,
    this.pressed = false,
    this.done = false,
    this.destructive = false,
  });

  final double size;
  final bool pressed;
  final bool done;
  final bool destructive;

  /// The width of the ring.
  static const double stroke = 4;

  /// The diameter the ring's texture was baked for: its ring is [stroke]
  /// wide at this size.
  static const double bakedFor = 64;

  /// The ring's shape, ready for the shader (red: distance from the edge,
  /// green: the shape). Baked by `tool/liquid_metal/bake_test.dart`.
  static const String ringTexture = 'assets/brand/knob_ring_metal.png';

  static const double _glyph = 26;

  /// The arrow at the icon font's heaviest: it has to read as a thing to
  /// push.
  static const double _glyphWeight = 700;

  @override
  Widget build(BuildContext context) {
    final disc = _Disc.of(context.colors.brightness, destructive: destructive);
    return SizedBox.square(
      dimension: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: pressed ? 1 : 0),
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        builder: (context, held, child) =>
            _LiquidRing(disc: disc, held: held, child: child!),
        child: Swap(
          scale: 0.8,
          duration: VaultMotion.quick,
          child: Icon(
            done ? VaultIcons.check : VaultIcons.arrowForward,
            key: ValueKey(done),
            size: _glyph,
            weight: _glyphWeight,
            color: disc.glyph,
          ),
        ),
      ),
    );
  }
}

/// The colours of the liquid ring's disc: a soft black, lighter in light
/// mode, and plum where the slide removes something.
class _Disc {
  const _Disc(
    this.top,
    this.bottom,
    this.glyph, [
    this.ringTint = Colors.white,
  ]);

  factory _Disc.of(Brightness brightness, {required bool destructive}) {
    final dark = brightness == Brightness.dark;
    if (destructive) return dark ? _dangerDark : _dangerLight;
    return dark ? _dark : _light;
  }

  static const _light = _Disc(
    BrandMetal.discTopLight,
    BrandMetal.discBottomLight,
    BrandMetal.discGlyphLight,
  );
  static const _dark = _Disc(
    BrandMetal.discTopDark,
    BrandMetal.discBottomDark,
    BrandMetal.discGlyphDark,
  );
  static const _dangerLight = _Disc(
    BrandMetal.discDangerTopLight,
    BrandMetal.discDangerBottomLight,
    BrandMetal.discDangerGlyph,
    BrandMetal.ringDangerTint,
  );
  static const _dangerDark = _Disc(
    BrandMetal.discDangerTopDark,
    BrandMetal.discDangerBottomDark,
    BrandMetal.discDangerGlyph,
    BrandMetal.ringDangerTint,
  );

  final Color top;
  final Color bottom;
  final Color glyph;

  /// Burnt into the metal of the ring. White leaves it as it is.
  final Color ringTint;
}

/// A soft black disc, and around it a ring of liquid metal
/// [MetalKnob.stroke] wide.
class _LiquidRing extends StatelessWidget {
  const _LiquidRing({
    required this.disc,
    required this.held,
    required this.child,
  });

  final _Disc disc;

  /// 0 at rest, 1 held.
  final double held;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // The disc reaches a little under the ring, so no gap shows between.
        Padding(
          padding: const EdgeInsets.all(MetalKnob.stroke - 1),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [disc.top, disc.bottom],
              ),
            ),
            position: DecorationPosition.background,
            child: DecoratedBox(
              // Held: the black lifts a little, as a dark button does.
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: BrandMetal.discHeld.withValues(
                  alpha: BrandMetal.discHeld.a * held,
                ),
              ),
            ),
          ),
        ),
        // Hard-edged bands with little colour in them: chrome, not oil.
        ExcludeSemantics(
          child: LiquidMetal(
            image: const AssetImage(MetalKnob.ringTexture),
            colorTint: disc.ringTint,
            scale: 1,
            repetition: 2,
            softness: 0.1,
            shiftRed: 0.08,
            shiftBlue: 0.08,
            distortion: 0.07,
            contour: 0.4,
          ),
        ),
        Center(child: child),
      ],
    );
  }
}
