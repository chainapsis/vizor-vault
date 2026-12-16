part of 'slide_to_approve.dart';

double _approvalTrackHeight(
  BuildContext context,
  double width,
  String label,
  double knobDiameter,
) {
  final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
  final compactExtent = (VaultSizing.slider * scale)
      .clamp(VaultSizing.slider, 80)
      .toDouble();
  final minimum = math.max(
    math.max(
      compactExtent,
      _approvalLabelHeight(context, double.infinity, '\n') +
          VaultSpacing.xxs +
          6,
    ),
    _approvalLabelHeight(
          context,
          width.isFinite ? math.max(0.0, width - knobDiameter - 20) : width,
          label,
        ) +
        16,
  );

  if (!width.isFinite || width <= knobDiameter + 20) return minimum;
  final captionWidth = width - knobDiameter - 20;
  final caption = _approvalCaption(context, captionWidth, label);
  final painter = TextPainter(
    text: caption.span,
    textDirection: Directionality.of(context),
    textAlign: TextAlign.center,
    textScaler: MediaQuery.textScalerOf(context),
  )..setPlaceholderDimensions(caption.dimensions);
  painter.layout(maxWidth: captionWidth);
  final boxes = painter.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: painter.plainText.length),
  );
  final textHeight = painter.height;
  final textLeft = knobDiameter + 8 + (captionWidth - painter.width) / 2;
  painter.dispose();

  // Fixed vertical padding fits a rectangle, but not the pill's end curves.
  // Keep the caption width/wrapping and grow only the track until its actual
  // text/inline-number boxes fit the unchanged rounded clip.
  bool fits(double height) {
    final clip = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, width, height),
      Radius.circular(VaultRadii.approval),
    );
    final offset = Offset(textLeft, (height - textHeight) / 2);
    return boxes.every((box) {
      final rect = box.toRect().shift(offset);
      return [
        rect.topLeft,
        rect.topRight,
        rect.bottomLeft,
        rect.bottomRight,
      ].every(clip.contains);
    });
  }

  if (fits(minimum)) return minimum;
  var low = minimum;
  // At this height the entire caption lies between the rounded end regions.
  var high = math.max(minimum, textHeight + width);
  for (var step = 0; step < 12; step++) {
    final middle = (low + high) / 2;
    if (fits(middle)) {
      high = middle;
    } else {
      low = middle;
    }
  }
  return high.ceilToDouble();
}

double _approvalLabelHeight(BuildContext context, double width, String label) {
  final caption = _approvalCaption(context, width, label);
  final painter = TextPainter(
    text: caption.span,
    textDirection: Directionality.of(context),
    textAlign: TextAlign.center,
    textScaler: MediaQuery.textScalerOf(context),
  )..setPlaceholderDimensions(caption.dimensions);
  painter.layout(maxWidth: width);
  final height = painter.height;
  painter.dispose();
  return height;
}

final _approvalNumber = RegExp(r'[+-]?\d[\d,]*(?:\.\d+)?');

String _approvalVisibleLabel(
  BuildContext context,
  String label,
  String? compactLabel,
) => label;

/// Keeps numeric tokens together when they fit. The pill grows for wrapped
/// captions at the selected text scale.
({TextSpan span, List<PlaceholderDimensions> dimensions}) _approvalCaption(
  BuildContext context,
  double width,
  String label, {
  Color? color,
  TextStyle? textStyle,
}) {
  var base = DefaultTextStyle.of(context).style
      .merge(textStyle ?? VaultType.action)
      .copyWith(color: color);
  if (MediaQuery.boldTextOf(context)) {
    base = base.copyWith(fontWeight: FontWeight.bold);
  }
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  final style = base;
  final fontSize = style.fontSize!;
  final factor = scaler.scale(fontSize) / fontSize;
  final spans = <InlineSpan>[];
  final dimensions = <PlaceholderDimensions>[];
  (Size, double) measureNumber(String value) {
    final measure = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: direction,
      textScaler: TextScaler.noScaling,
    )..layout();
    final size = measure.size;
    final baseline = measure.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    measure.dispose();
    return (size, baseline);
  }

  void addNumber(String value, Size size, double baseline) {
    dimensions.add(
      PlaceholderDimensions(
        size: size * factor,
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        baselineOffset: baseline * factor,
      ),
    );
    spans.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: Text(
            value,
            style: style,
            softWrap: false,
            maxLines: 1,
            overflow: TextOverflow.visible,
            textScaler: TextScaler.noScaling,
          ),
        ),
      ),
    );
  }

  var start = 0;
  for (final match in _approvalNumber.allMatches(label)) {
    spans.add(TextSpan(text: label.substring(start, match.start)));
    final value = match.group(0)!;
    final (size, baseline) = measureNumber(value);
    if (size.width * factor <= width) {
      addNumber(value, size, baseline);
    } else {
      final decimal = value.indexOf('.') + 1;
      final runs = decimal == 0
          ? [value]
          : [value.substring(0, decimal), value.substring(decimal)];
      for (final run in runs) {
        final (runSize, runBaseline) = measureNumber(run);
        if (runSize.width * factor <= width) {
          addNumber(run, runSize, runBaseline);
        } else {
          spans.add(TextSpan(text: run));
        }
      }
    }
    start = match.end;
  }
  spans.add(TextSpan(text: label.substring(start)));
  return (
    span: TextSpan(style: style, children: spans),
    dimensions: dimensions,
  );
}
