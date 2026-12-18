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
    disclosurePadding: const EdgeInsets.symmetric(horizontal: VaultSpacing.md),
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
