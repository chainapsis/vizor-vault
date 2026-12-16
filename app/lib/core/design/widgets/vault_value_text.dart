part of 'vault_components.dart';

/// Splits all eight fractional digits, retaining insignificant zeros in a
/// secondary colour without rounding or changing the native amount.
({String significant, String trailing}) splitZat(int amount) {
  if (amount < 0) throw const FormatException('Negative amount');
  final whole = amount ~/ 100000000;
  final fraction = (amount % 100000000).toString().padLeft(8, '0');
  final full = '$whole.$fraction';
  var end = full.length;
  final dot = full.indexOf('.');
  while (end > dot + 1 && full[end - 1] == '0') {
    end--;
  }
  if (end == dot + 1) end = dot;
  return (significant: full.substring(0, end), trailing: full.substring(end));
}

/// Exact amount spans without insignificant trailing zeros and with an optional unit.
List<InlineSpan> vaultAmountSpans(
  BuildContext context,
  int amount, {
  String sign = '',
  bool unit = true,
  TextStyle? unitStyle,
}) {
  final parts = splitZat(amount);
  return [
    TextSpan(text: '$sign${parts.significant}'),
    if (unit)
      TextSpan(text: '\u00a0${ReviewCurrency.of(context)}', style: unitStyle),
  ];
}

/// An exact network amount. Semantics always read the complete canonical value.
class VaultAmountText extends StatelessWidget {
  const VaultAmountText(
    this.amount, {
    this.style,
    this.unitStyle,
    this.sign = '',
    this.unit = true,
    this.textAlign,
    this.semanticsLabel,
    super.key,
  });
  final int amount;
  final TextStyle? style;
  final TextStyle? unitStyle;
  final String sign;
  final bool unit;
  final TextAlign? textAlign;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: switch (textAlign) {
      TextAlign.end => AlignmentDirectional.centerEnd,
      TextAlign.right => Alignment.centerRight,
      TextAlign.center => Alignment.center,
      _ => AlignmentDirectional.centerStart,
    },
    child: Text.rich(
      TextSpan(
        style: (style ?? const TextStyle()).copyWith(
          fontFeatures:
              style?.fontFeatures ?? const [FontFeature.tabularFigures()],
        ),
        children: vaultAmountSpans(
          context,
          amount,
          sign: sign,
          unit: unit,
          unitStyle: unitStyle,
        ),
      ),
      textAlign: textAlign,
      softWrap: false,
      maxLines: 1,
      semanticsLabel:
          semanticsLabel ?? '$sign${ReviewCurrency.amount(context, amount)}',
    ),
  );
}

/// A complete address or identifier in four-character groups after its
/// known human-readable address prefix. Lines break only between groups;
/// semantics read the original value. No selection or clipboard.
class VaultChunkedValue extends StatelessWidget {
  const VaultChunkedValue(
    this.value, {
    this.style,
    this.color,
    this.alternateColor,
    this.semanticsLabel,
    this.alignedColumns = false,
    this.groupBuilder,
    super.key,
  });
  final String value;
  final TextStyle? style;
  final Color? color;
  final Color? alternateColor;
  final String? semanticsLabel;
  final bool alignedColumns;
  final List<String> Function(String)? groupBuilder;

  static List<String> groups(String value) => currentReviewAddressGroups(value);

  @override
  Widget build(BuildContext context) {
    final parts = (groupBuilder ?? groups)(value);
    final primary = color ?? Theme.of(context).colorScheme.onSurface;
    final alternate = alternateColor ?? context.secondaryText;
    if (alignedColumns) {
      final face = style ?? VaultType.value;
      return Semantics(
        label: semanticsLabel ?? value,
        excludeSemantics: true,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: Colors.transparent,
            child: LayoutBuilder(
              builder: (context, bounds) {
                final measure = TextPainter(
                  textDirection: TextDirection.ltr,
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: 1,
                );
                var widest = 0.0;
                for (final group in parts) {
                  measure.text = TextSpan(text: group, style: face);
                  measure.layout();
                  widest = math.max(widest, measure.width.ceilToDouble());
                }
                measure.dispose();
                const gap = 8.0;
                final cell = math.min(bounds.maxWidth, widest);
                final columns = math.min(
                  parts.length,
                  ((bounds.maxWidth + gap) / (cell + gap)).floor().clamp(1, 6),
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var start = 0; start < parts.length; start += columns)
                      Padding(
                        padding: EdgeInsets.only(top: start == 0 ? 0 : 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (var column = 0; column < columns; column++)
                              SizedBox(
                                width: cell,
                                child: start + column >= parts.length
                                    ? null
                                    : Text(
                                        parts[start + column],
                                        style: face.copyWith(
                                          color:
                                              (start ~/ columns + column).isEven
                                              ? primary
                                              : alternate,
                                        ),
                                      ),
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text.rich(
        TextSpan(
          style: (style ?? VaultType.value),
          children: [
            for (var i = 0; i < parts.length; i++)
              TextSpan(
                text: i == parts.length - 1 ? parts[i] : '${parts[i]} ',
                style: TextStyle(color: i.isOdd ? alternate : primary),
              ),
          ],
        ),
        textAlign: TextAlign.start,
        softWrap: true,
        overflow: TextOverflow.visible,
        semanticsLabel: semanticsLabel ?? value,
      ),
    );
  }
}
