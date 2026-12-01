import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import 'balanced_title.dart';

/// Fits whole status-title words before allowing breaks at the body-size floor.
class VaultStatusTitle extends StatelessWidget {
  const VaultStatusTitle(
    this.title, {
    super.key,
    this.color,
    this.textStyle,
    this.textAlign = TextAlign.center,
  });

  final String title;
  final Color? color;
  final TextStyle? textStyle;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(
      (textStyle ?? VaultType.status).copyWith(
        color: color ?? Theme.of(context).colorScheme.onSurface,
      ),
    );
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final layout = balancedTitleLayout(
          title: title,
          style: style,
          scaler: scaler,
          direction: direction,
          locale: locale,
          maxWidth: bounds.maxWidth,
          bold: MediaQuery.boldTextOf(context),
        );
        final text = Text(
          title,
          textAlign: textAlign,
          textDirection: direction,
          textScaler: scaler,
          locale: locale,
          style: layout.style,
        );
        if (!bounds.hasBoundedWidth || layout.width == bounds.maxWidth) {
          return text;
        }
        return Align(
          alignment: switch (textAlign) {
            TextAlign.start => AlignmentDirectional.centerStart,
            TextAlign.end => AlignmentDirectional.centerEnd,
            TextAlign.left => Alignment.centerLeft,
            TextAlign.right => Alignment.centerRight,
            _ => Alignment.center,
          },
          child: SizedBox(width: layout.width, child: text),
        );
      },
    );
  }
}
