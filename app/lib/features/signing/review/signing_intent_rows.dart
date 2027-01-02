part of 'signing_intent_review.dart';

class ReviewMessageRow extends StatelessWidget {
  const ReviewMessageRow({
    super.key,
    required this.value,
    this.label = ScreenCopy.memo,
  });
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => reviewMemoDisclosure(
    text: value,
    label: label,
    summaryRow: true,
    disclosurePadding: const EdgeInsets.symmetric(horizontal: VaultSpace.md),
    style: context.type.body,
    shortContent: DetailRow(
      label: label,
      valueContent: Text(
        memoDirectionalText(value),
        semanticsLabel: value,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.end,
      ),
    ),
  );
}

/// Reuses the shared disclosure only when the existing memo needs more than
/// two lines. The full escaped text remains available to accessibility.
/// The caller supplies [disclosurePadding] when its short row owns its inset.
Widget reviewMemoDisclosure({
  required String text,
  required TextStyle style,
  required Widget shortContent,
  String label = ScreenCopy.memo,
  bool summaryRow = false,
  EdgeInsetsGeometry disclosurePadding = EdgeInsets.zero,
}) => LayoutBuilder(
  builder: (context, bounds) {
    if (text == ScreenCopy.intentNone || text == ScreenCopy.memoDataDetails) {
      return shortContent;
    }
    final stacked = summaryRow && VaultFactRow.stacks(context, bounds.maxWidth);
    final valueWidth = summaryRow && !stacked
        ? (bounds.maxWidth - 12) * 2 / 3
        : bounds.maxWidth;
    final visibleText = memoDirectionalText(text);
    final painter = TextPainter(
      text: TextSpan(text: visibleText, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 2,
    )..layout(maxWidth: valueWidth);
    final long = painter.didExceedMaxLines;
    painter.dispose();
    if (!long) return shortContent;
    final title = Text(
      label,
      style: style.copyWith(color: context.colors.inkSecondary),
    );
    // Indexed batch labels can fill the disclosure width by themselves.
    // Stack only the disclosure so the two-line memo threshold is unchanged.
    final stackPreview = stacked || (summaryRow && label != ScreenCopy.memo);
    final preview = Column(
      crossAxisAlignment: stackPreview
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.end,
      children: [
        Text(
          visibleText,
          style: style,
          semanticsLabel: text,
          textDirection: TextDirection.ltr,
          textAlign: stackPreview ? TextAlign.start : TextAlign.end,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          ScreenCopy.showFullMemo,
          style: context.type.callout.copyWith(
            color: context.colors.ink,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
    return VaultDisclosureRow(
      tilePadding: disclosurePadding,
      childrenPadding: disclosurePadding.add(
        const EdgeInsetsDirectional.only(end: 28, bottom: 14),
      ),
      title: title,
      collapsedTitle: stackPreview
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [title, const SizedBox(height: 4), preview],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(width: 12),
                Expanded(child: preview),
              ],
            ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          visibleText,
          style: style,
          semanticsLabel: text,
          textDirection: TextDirection.ltr,
        ),
      ],
    );
  },
);
