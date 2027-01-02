import 'package:material_ui/material_ui.dart';

/// The title of a result grows with the system text size up to 1.5x, so what it
/// reports about stays on a narrow phone.
TextScaler resultTitleScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5);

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
