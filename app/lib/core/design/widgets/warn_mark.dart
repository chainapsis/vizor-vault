// Drawing adapted from the designer prototype, lib/core/widgets/warn_mark.dart.
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';

/// The warning mark: an amber disc with a dark "!".
///
/// One drawing for every place a warning is marked (status rows, notes,
/// chips, the scanner), so the mark is the same yellow and the same shape
/// wherever it appears. The amber is too light for the page to show through
/// the "!" and still be read, so the "!" is filled in dark: a disc drawn
/// behind the symbol, hidden by its circle everywhere but the hole.
class WarnMark extends StatelessWidget {
  const WarnMark({super.key, this.size = 20, this.colors});

  /// The disc's diameter.
  final double size;

  /// The palette to draw from, where a surface keeps one whatever the theme
  /// (the scanner is always dark). The theme's own unless set.
  final VaultColors? colors;

  @override
  Widget build(BuildContext context) {
    final c = colors ?? context.colors;
    // The symbol's circle fills about five sixths of its box, so the symbol
    // is drawn a little larger than the slot to bring the circle to [size].
    return SizedBox.square(
      dimension: size,
      child: OverflowBox(
        maxWidth: size * 1.2,
        maxHeight: size * 1.2,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: size * 0.62,
              height: size * 0.62,
              decoration: BoxDecoration(
                color: c.onWarn,
                shape: BoxShape.circle,
              ),
            ),
            Icon(VaultIcons.warnFill, size: size * 1.2, color: c.warn),
          ],
        ),
      ),
    );
  }
}
