// Adapted from Nikita’s Vault UI: lib/core/widgets/badge_note.dart.
// Source SHA-256: 822860ea585c6e173704ed5cd8ed6f093e90d7d8aa3e5b05242b0ed58478ea7d.
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'dashed_outline.dart';
import 'balanced_text.dart';

/// A dashed, low-key note with a symbol sitting on its top edge.
///
/// Sits on the page canvas: the symbol covers the outline behind it with the
/// canvas colour.
class BadgeNote extends StatelessWidget {
  const BadgeNote({
    super.key,
    this.icon,
    required this.text,
    this.color,
    this.mark,
    this.balanceText = true,
  }) : assert(icon != null || mark != null);

  final IconData? icon;
  final Widget? mark;
  final bool balanceText;
  final String text;

  /// The symbol's colour; the brand accent unless set.
  final Color? color;

  static const _badge = 28.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final textStyle = context.type.callout.copyWith(
      fontWeight: FontWeight.w600,
      color: c.inkSecondary,
    );
    return Padding(
      padding: const EdgeInsets.only(top: _badge / 2),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.topCenter,
        children: [
          CustomPaint(
            painter: DashedOutlinePainter(
              color: c.surfacePressed,
              radius: 24,
              dash: 5,
              gap: 7,
              strokeWidth: 2,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
              child: SizedBox(
                width: double.infinity,
                child: balanceText
                    ? BalancedText(
                        text,
                        textAlign: TextAlign.center,
                        style: textStyle,
                      )
                    : Text(text, textAlign: TextAlign.center, style: textStyle),
              ),
            ),
          ),
          Positioned(
            top: -_badge / 2,
            child: Container(
              color: c.canvas,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox.square(
                dimension: _badge,
                child: Center(
                  child:
                      mark ??
                      Icon(icon, size: _badge, color: color ?? c.accent),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
