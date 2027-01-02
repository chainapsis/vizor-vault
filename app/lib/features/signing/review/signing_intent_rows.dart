part of 'signing_intent_review.dart';

class ReviewMessageRow extends StatelessWidget {
  const ReviewMessageRow({
    super.key,
    required this.value,
    this.status = ScreenCopy.intentNone,
    this.label = ScreenCopy.memo,
  });
  final String label;

  /// The memo's own words, or null when there are none to show.
  final String? value;

  /// What Vault says in place of a missing [value]. It is never quoted.
  final String status;

  @override
  Widget build(BuildContext context) {
    final memo = value;
    if (memo == null || memo.isEmpty) {
      return DetailRow(
        label: label,
        value: status,
        valueColor: context.colors.inkSecondary,
      );
    }
    return reviewMemoDisclosure(
      text: memo,
      label: label,
      summaryRow: true,
      disclosurePadding: const EdgeInsets.symmetric(horizontal: VaultSpace.md),
      style: context.type.body,
      shortContent: DetailRow(
        label: label,
        valueContent: ReviewMemoText(memo, textAlign: TextAlign.end),
      ),
    );
  }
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
    final stacked = summaryRow && VaultFactRow.stacks(context, bounds.maxWidth);
    final valueWidth = summaryRow && !stacked
        ? (bounds.maxWidth - 12) * 2 / 3
        : bounds.maxWidth;
    final painter = TextPainter(
      text: TextSpan(text: ReviewMemoText.visible(text), style: style),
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
        ReviewMemoText(
          text,
          style: style,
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
      children: [ReviewMemoText(text, style: style)],
    );
  },
);
