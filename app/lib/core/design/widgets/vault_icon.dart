import 'package:material_ui/material_ui.dart';

import '../theme/vault_icons.dart';
import 'vault_icon_paths.g.dart';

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
    final symbol = _headerBack ? VaultIcons.back : _symbol(glyph);
    return Semantics(
      label: semanticLabel,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: dimension,
          child: Center(
            child: symbol != null
                ? IconTheme.merge(
                    data: const IconThemeData(
                      opacity: 1,
                      applyTextScaling: false,
                    ),
                    child: Icon(
                      symbol,
                      size: dimension,
                      color: resolvedColor,
                      fill: 1,
                    ),
                  )
                : CustomPaint(
                    size: Size.square(dimension),
                    painter: _VaultIconPainter(glyph, resolvedColor),
                  ),
          ),
        ),
      ),
    );
  }
}

// Keep product-specific artwork and unmatched glyphs on their existing paths.
IconData? _symbol(VaultGlyph glyph) => switch (glyph) {
  VaultGlyph.back => VaultIcons.backAndroid,
  VaultGlyph.blocked => VaultIcons.forbid,
  VaultGlyph.check => VaultIcons.check,
  VaultGlyph.close => VaultIcons.close,
  VaultGlyph.flask => VaultIcons.experimental,
  VaultGlyph.globe => VaultIcons.network,
  VaultGlyph.info => VaultIcons.info,
  VaultGlyph.lock => VaultIcons.lock,
  VaultGlyph.qr => VaultIcons.qrCode,
  VaultGlyph.qrScan => VaultIcons.scan,
  VaultGlyph.retry => VaultIcons.rotate,
  VaultGlyph.chevronRight ||
  VaultGlyph.chevronForward => VaultIcons.chevronRight,
  VaultGlyph.wallet => VaultIcons.wallet,
  VaultGlyph.warning => VaultIcons.warnFill,
  _ => null,
};

class _VaultIconPainter extends CustomPainter {
  const _VaultIconPainter(this.glyph, this.color);

  final VaultGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    canvas.drawPath(vaultIconPath(glyph), Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VaultIconPainter oldDelegate) =>
      glyph != oldDelegate.glyph || color != oldDelegate.color;
}
