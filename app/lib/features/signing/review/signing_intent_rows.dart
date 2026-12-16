part of 'signing_intent_review.dart';

enum _IntentMarkTone { source, shielded, transparent }

class _IntentMark extends StatelessWidget {
  const _IntentMark({required this.icon, required this.tone});
  static const diameter = 40.0;
  final VaultGlyph icon;
  final _IntentMarkTone tone;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = switch (tone) {
      _IntentMarkTone.source => Theme.of(context).colorScheme.onSurface,
      _IntentMarkTone.shielded =>
        dark ? VaultColors.dark.accentInk : VaultColors.light.accent,
      _IntentMarkTone.transparent =>
        dark ? VaultColors.dark.warnInk : VaultColors.light.warnInk,
    };
    return ExcludeSemantics(
      child: Container(
        width: diameter,
        height: diameter,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          shape: BoxShape.circle,
          border: Border.all(
            color: dark
                ? VaultColors.dark.surfaceSunken
                : VaultColors.light.surfaceSunken,
          ),
        ),
        child: VaultIcon(icon, size: 20, color: color),
      ),
    );
  }
}

class _VotingFactRow extends StatelessWidget {
  const _VotingFactRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: VaultRequestFactRow(
        label: label,
        value: value,
        valueFontWeight: FontWeight.w400,
      ),
    ),
  );
}

/// A shared review/response card row with a stable right edge and exact value.
/// The memo row with the existing full-text disclosure boundary.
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

class IntentSummaryRow extends StatelessWidget {
  const IntentSummaryRow({
    super.key,
    required this.label,
    this.value,
    this.amountZat,
    this.strong = false,
    this.dense = false,
    this.memo = false,
  });
  final String label;
  final String? value;
  final int? amountZat;
  final bool strong, dense, memo;
  @override
  Widget build(BuildContext context) {
    final compact = dense && MediaQuery.textScalerOf(context).scale(16) <= 17;
    final isMemo =
        memo ||
        label == ScreenCopy.memo ||
        label.startsWith('${ScreenCopy.memo} ');
    final row = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: compact
            ? 34
            : strong
            ? 52
            : 48,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: compact ? 6 : 12),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final stacked = VaultFactRow.stacks(context, bounds.maxWidth);
            final labelWidget = Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: strong
                    ? Theme.of(context).colorScheme.onSurface
                    : context.secondaryText,
                fontSize: 16,
                height: 22 / 16,
                fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
              ),
            );
            final valueWidget = amountZat == null
                ? Text(
                    isMemo ? memoDirectionalText(value ?? '') : value ?? '',
                    semanticsLabel: isMemo ? value : null,
                    textDirection: isMemo ? TextDirection.ltr : null,
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(height: 22 / 16),
                  )
                : VaultAmountText(
                    amountZat!,
                    style: VaultType.value.copyWith(fontSize: 14),
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                  );
            return stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      labelWidget,
                      const SizedBox(height: 4),
                      valueWidget,
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: labelWidget),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: Align(
                          alignment: Alignment.topRight,
                          child: valueWidget,
                        ),
                      ),
                    ],
                  );
          },
        ),
      ),
    );
    return isMemo && value != null
        ? reviewMemoDisclosure(
            text: value!,
            label: label,
            summaryRow: true,
            style: DefaultTextStyle.of(context).style
                .copyWith(fontSize: 16, height: 22 / 16),
            shortContent: row,
          )
        : row;
  }
}
