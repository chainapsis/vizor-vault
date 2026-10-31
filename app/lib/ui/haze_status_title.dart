import 'package:flutter/material.dart';

import 'design_tokens.dart';

/// Fits whole status-title words before allowing breaks at the body-size floor.
class HazeStatusTitle extends StatelessWidget {
  const HazeStatusTitle(
    this.title, {
    super.key,
    this.color,
    this.textAlign = TextAlign.center,
  });

  final String title;
  final Color? color;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(
      HazeType.status.copyWith(
        color: color ?? Theme.of(context).colorScheme.onSurface,
      ),
    );
    final measuredStyle = MediaQuery.boldTextOf(context)
        ? style.merge(const TextStyle(fontWeight: FontWeight.bold))
        : style;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    // Keep nonbreaking spaces within one measured run, as in the actual text.
    final words = title
        .split(RegExp(r'[^\S\u00a0\u2007\u202f]+', unicode: true))
        .where((word) => word.isNotEmpty)
        .toList(growable: false);

    return LayoutBuilder(
      builder: (context, bounds) {
        bool fits(double fontSize) {
          final painter = TextPainter(
            textDirection: direction,
            textScaler: scaler,
            locale: locale,
          );
          try {
            for (final word in words) {
              painter.text = TextSpan(
                text: word,
                style: measuredStyle.copyWith(fontSize: fontSize),
              );
              painter.layout();
              if (painter.width > bounds.maxWidth) return false;
            }
            return true;
          } finally {
            painter.dispose();
          }
        }

        var fontSize = HazeType.status.fontSize!;
        if (bounds.hasBoundedWidth && !fits(fontSize)) {
          const floor = 16.0;
          var lower = floor;
          var upper = fontSize;
          if (fits(floor)) {
            while (upper - lower > .01) {
              final middle = (lower + upper) / 2;
              if (fits(middle)) {
                lower = middle;
              } else {
                upper = middle;
              }
            }
          }
          fontSize = lower;
        }
        return Text(
          title,
          textAlign: textAlign,
          textDirection: direction,
          textScaler: scaler,
          locale: locale,
          style: style.copyWith(fontSize: fontSize),
        );
      },
    );
  }
}
