part of 'vault_components.dart';

/// Scope labels shown identically above a review and in its decision dock.
class VaultScopeLine extends StatelessWidget {
  const VaultScopeLine({
    required this.labels,
    this.cautionLabels = const {},
    super.key,
  });
  final List<String> labels;
  final Set<String> cautionLabels;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final label in labels)
        DecoratedBox(
          decoration: BoxDecoration(
            color: cautionLabels.contains(label)
                ? context.warningMark.withValues(alpha: 0.12)
                : context.groupedSurface,
            // Read-only context uses the grouped-surface radius.
            borderRadius: BorderRadius.circular(VaultRadii.surface),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              label,
              softWrap: !label.contains('Account '),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: cautionLabels.contains(label)
                    ? context.warningMark
                    : null,
              ),
            ),
          ),
        ),
    ],
  );
}

/// Label at the leading edge, value at the trailing edge; stacks at large text.
class VaultFactRow extends StatelessWidget {
  const VaultFactRow({
    required this.label,
    this.value,
    this.valueChild,
    this.labelChild,
    this.labelStyle,
    this.valueStyle,
    this.semanticsIdentifier,
    super.key,
  }) : assert(value != null || valueChild != null);
  final String label;
  final String? value;
  final Widget? valueChild;

  /// Optional label widget (for example an icon with the label text); [label]
  /// stays the plain-text name of the fact.
  final Widget? labelChild;
  final TextStyle? labelStyle;
  final TextStyle? valueStyle;
  final String? semanticsIdentifier;

  static bool stacks(BuildContext context, double width) =>
      width < 280 || MediaQuery.textScalerOf(context).scale(14) >= 21;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final stacked = stacks(context, bounds.maxWidth);
      final labelWidget =
          labelChild ??
          Text(
            _keepAccountOrdinalTogether(label),
            style:
                labelStyle ??
                Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  height: 22 / 16,
                ),
          );
      final valueWidget =
          valueChild ??
          Text(
            _keepAccountOrdinalTogether(value!),
            textAlign: stacked ? TextAlign.start : TextAlign.end,
            style:
                valueStyle ??
                Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: context.secondaryText,
                  fontSize: 16,
                  height: 22 / 16,
                ),
          );
      final row = MergeSemantics(
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  labelWidget,
                  const SizedBox(height: VaultSpacing.xxs),
                  valueWidget,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: labelWidget),
                  const SizedBox(width: VaultSpacing.md),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: bounds.maxWidth * 0.6,
                    ),
                    child: valueWidget,
                  ),
                ],
              ),
      );
      return VaultIdentifiedSemantics(
        identifier: semanticsIdentifier,
        child: row,
      );
    },
  );
}

/// A request-supplied label/value pair. At normal text sizes the label keeps
/// its intrinsic width and the value owns the remaining width; large text
/// stacks without hiding either fact.
class VaultRequestFactRow extends StatelessWidget {
  const VaultRequestFactRow({
    super.key,
    required this.label,
    required this.value,
    this.valueFontWeight = FontWeight.w500,
  });

  final String label;
  final String value;
  final FontWeight valueFontWeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final stacked = VaultFactRow.stacks(context, bounds.maxWidth);
      final labelWidget = Text(
        _keepAccountOrdinalTogether(label),
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: context.secondaryText,
          fontSize: 16,
          height: 21 / 16,
          fontWeight: FontWeight.w400,
        ),
      );
      final valueWidget = Text(
        _keepAccountOrdinalTogether(value),
        textAlign: stacked ? TextAlign.start : TextAlign.end,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: 16,
          height: 21 / 16,
          fontWeight: valueFontWeight,
        ),
      );
      return MergeSemantics(
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  labelWidget,
                  const SizedBox(height: VaultSpacing.xxs),
                  valueWidget,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(child: labelWidget),
                  const SizedBox(width: VaultSpacing.md),
                  Expanded(child: valueWidget),
                ],
              ),
      );
    },
  );
}

String _keepAccountOrdinalTogether(String value) => value.replaceAllMapped(
  RegExp(r'\bAccount ([0-9]+)\b'),
  (match) => ScreenCopy.accountNumberNonBreaking(match[1]!),
);
