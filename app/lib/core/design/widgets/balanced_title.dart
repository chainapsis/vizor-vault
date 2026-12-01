import 'package:material_ui/material_ui.dart';

/// Keeps the existing title role and line count while balancing wrapped words.
({TextStyle style, double width}) balancedTitleLayout({
  required String title,
  required TextStyle style,
  required TextScaler scaler,
  required TextDirection direction,
  required double maxWidth,
  Locale? locale,
  StrutStyle? strutStyle,
  bool bold = false,
  bool softWrap = true,
}) {
  if (!maxWidth.isFinite || maxWidth <= 0 || title.isEmpty) {
    return (style: style, width: maxWidth);
  }
  final measuredStyle = bold
      ? style.merge(const TextStyle(fontWeight: FontWeight.bold))
      : style;
  final words = title
      .split(RegExp(r'[^\S\u00a0\u2007\u202f]+', unicode: true))
      .where((word) => word.isNotEmpty);
  final painter = TextPainter(
    textDirection: direction,
    textScaler: scaler,
    locale: locale,
    strutStyle: strutStyle,
  );
  try {
    double wordWidth(TextPainter wordPainter, String word) {
      // Paragraph width can round down while a word's selection box still
      // extends beyond it, particularly with scaled display type.
      final boxes = wordPainter.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: word.length),
      );
      var width = wordPainter.width;
      for (final box in boxes) {
        if (box.right > width) width = box.right;
      }
      return width;
    }

    bool fits(double size) {
      for (final word in words) {
        painter.text = TextSpan(
          text: word,
          style: measuredStyle.copyWith(fontSize: size),
        );
        painter.layout();
        if (wordWidth(painter, word) > maxWidth) return false;
      }
      return true;
    }

    var fontSize = style.fontSize!;
    if (!fits(fontSize)) {
      final floor = fontSize < 16 ? fontSize : 16.0;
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
    final fitted = style.copyWith(fontSize: fontSize);
    painter.text = TextSpan(
      text: title,
      style: measuredStyle.copyWith(fontSize: fontSize),
    );
    painter.layout(maxWidth: maxWidth);
    final lines = painter.computeLineMetrics();
    // Single-line titles and deliberate hard breaks keep their old geometry.
    if (!softWrap || lines.length < 2 || title.contains('\n')) {
      return (style: fitted, width: maxWidth);
    }
    var lower = 0.0;
    for (final word in words) {
      final wordPainter = TextPainter(
        text: TextSpan(text: word, style: painter.text!.style),
        textDirection: direction,
        textScaler: scaler,
        locale: locale,
      )..layout();
      final width = wordWidth(wordPainter, word);
      if (width > lower) lower = width;
      wordPainter.dispose();
    }
    if (lower >= maxWidth) return (style: fitted, width: maxWidth);
    var upper = maxWidth;
    while (upper - lower > .1) {
      final middle = (lower + upper) / 2;
      painter.layout(maxWidth: middle);
      if (painter.computeLineMetrics().length <= lines.length) {
        upper = middle;
      } else {
        lower = middle;
      }
    }
    return (style: fitted, width: upper);
  } finally {
    painter.dispose();
  }
}

/// Preserves the caller's text identity and properties inside a balanced header.
class VaultBalancedHeaderTitle extends StatelessWidget {
  const VaultBalancedHeaderTitle(this.title, {super.key});
  final Text title;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final defaults = DefaultTextStyle.of(context);
      final direction = title.textDirection ?? Directionality.of(context);
      final scaler = title.textScaler ?? MediaQuery.textScalerOf(context);
      final locale = title.locale ?? Localizations.maybeLocaleOf(context);
      final layout = balancedTitleLayout(
        title: title.data!,
        style: defaults.style.merge(title.style),
        scaler: scaler,
        direction: direction,
        locale: locale,
        strutStyle: title.strutStyle,
        maxWidth: bounds.maxWidth,
        bold: MediaQuery.boldTextOf(context),
        softWrap: title.softWrap ?? defaults.softWrap,
      );
      final text = Text(
        title.data!,
        key: title.key,
        style: layout.style,
        strutStyle: title.strutStyle,
        textAlign: title.textAlign ?? TextAlign.center,
        textDirection: direction,
        locale: locale,
        softWrap: title.softWrap,
        overflow: title.overflow,
        textScaler: scaler,
        maxLines: title.maxLines,
        semanticsLabel: title.semanticsLabel,
        semanticsIdentifier: title.semanticsIdentifier,
        textWidthBasis: title.textWidthBasis,
        textHeightBehavior: title.textHeightBehavior,
        selectionColor: title.selectionColor,
      );
      if (!bounds.hasBoundedWidth || layout.width == bounds.maxWidth) {
        return text;
      }
      return Center(
        child: SizedBox(width: layout.width, child: text),
      );
    },
  );
}
