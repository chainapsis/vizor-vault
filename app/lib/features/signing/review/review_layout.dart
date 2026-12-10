import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';

/// Keeps the one-time caveat next to its kind title, wrapping at large text.
Widget reviewTitleWithExperimental(
  BuildContext context,
  String title, {
  double? availableWidth,
  TextStyle? titleStyle,
}) {
  final width = availableWidth ?? MediaQuery.sizeOf(context).width - 116;
  final boldText = MediaQuery.boldTextOf(context);
  final heading = (titleStyle ?? context.type.headline).copyWith(
    fontWeight: boldText ? FontWeight.bold : null,
  );
  final tagStyle = context.type.caption.copyWith(
    color: context.colors.warnInk,
    fontWeight: boldText ? FontWeight.bold : FontWeight.w600,
  );
  final scaler = MediaQuery.textScalerOf(context);
  Size measure(String text, TextStyle style, double maxWidth) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
    )..layout(maxWidth: maxWidth);
    final size = painter.size;
    painter.dispose();
    return size;
  }

  final titleSize = measure(title, heading, width);
  final tagSize = measure('Experimental', tagStyle, width - 12);
  final fits = titleSize.width + 8 + tagSize.width + 12 <= width;
  final height = fits
      ? (titleSize.height > tagSize.height + 4
            ? titleSize.height
            : tagSize.height + 4)
      : titleSize.height + 4 + tagSize.height + 4;
  return PreferredSize(
    preferredSize: Size(width, height),
    child: Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          softWrap: true,
          overflow: TextOverflow.visible,
          textScaler: scaler,
          style: heading,
        ),
        DecoratedBox(
          decoration: ShapeDecoration(
            shape: const StadiumBorder(),
            color: context.colors.warnSoft,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              'Experimental',
              softWrap: true,
              overflow: TextOverflow.visible,
              textScaler: scaler,
              style: tagStyle,
            ),
          ),
        ),
      ],
    ),
  );
}

/// The shared review regions. The caller owns scrolling and presentation.
class SigningReviewLayout extends StatelessWidget {
  const SigningReviewLayout({
    super.key,
    this.value,
    this.tags = const [],
    this.warnings = const [],
    required this.keyRows,
    this.details,
  });

  final Widget? value;
  final List<Widget> tags;
  final List<Widget> warnings;
  final List<Widget> keyRows;
  final Widget? details;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [?value, ...tags, ...warnings, ...keyRows, ?details],
  );
}

/// One 24-point gap around the kind's existing Details entry.
class ReviewDetailsEntry extends StatelessWidget {
  const ReviewDetailsEntry({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(top: 24), child: child);
}
