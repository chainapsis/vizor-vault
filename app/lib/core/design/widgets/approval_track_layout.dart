part of 'slide_to_approve.dart';

final _approvalNumber = RegExp(r'[+-]?\d[\d,]*(?:\.\d+)?');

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
