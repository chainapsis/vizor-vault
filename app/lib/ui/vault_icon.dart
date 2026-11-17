import 'package:material_ui/material_ui.dart';

import 'vault_icon_paths.g.dart';
import 'vault_draft_asset.dart';

export 'vault_icon_paths.g.dart' show VaultGlyph;

/// Approved fill geometry with the existing inherited icon presentation.
class VaultIcon extends StatelessWidget {
  const VaultIcon(
    this.glyph, {
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  }) : _headerBack = false;

  /// The approved top-bar export, without changing non-header arrow glyphs.
  const VaultIcon.headerBack({
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  }) : glyph = VaultGlyph.back,
       _headerBack = true;

  final bool _headerBack;

  final VaultGlyph glyph;
  final double? size;
  final Color? color;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final baseSize = size ?? theme.size ?? 24;
    final dimension = theme.applyTextScaling == true
        ? MediaQuery.textScalerOf(context).scale(baseSize)
        : baseSize;
    final ink = color ?? theme.color ?? Colors.black;
    final opacity = theme.opacity ?? 1;
    final resolvedColor = ink.withValues(alpha: ink.a * opacity);
    final mirror =
        Directionality.of(context) == TextDirection.rtl &&
        switch (glyph) {
          VaultGlyph.back || VaultGlyph.arrowRight || VaultGlyph.list => true,
          _ => false,
        };
    return Semantics(
      label: semanticLabel,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: dimension,
          child: Center(
            child: _headerBack
                ? Transform.flip(
                    flipX: Directionality.of(context) == TextDirection.ltr,
                    child: VaultDraftAsset(
                      'icon-chevron-left',
                      color: resolvedColor,
                    ),
                  )
                : CustomPaint(
                    size: Size.square(dimension),
                    painter: _VaultIconPainter(glyph, resolvedColor, mirror),
                  ),
          ),
        ),
      ),
    );
  }
}

class _VaultIconPainter extends CustomPainter {
  const _VaultIconPainter(this.glyph, this.color, this.mirror);

  final VaultGlyph glyph;
  final Color color;
  final bool mirror;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    if (mirror) {
      canvas.translate(24, 0);
      canvas.scale(-1, 1);
    }
    canvas.drawPath(vaultIconPath(glyph), Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VaultIconPainter oldDelegate) =>
      glyph != oldDelegate.glyph ||
      color != oldDelegate.color ||
      mirror != oldDelegate.mirror;
}
