part of 'vault_components.dart';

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
  }) : _request = false,
       assert(value != null || valueChild != null);

  /// Request labels keep their intrinsic width and values fill the remainder.
  const VaultFactRow.request({
    super.key,
    required this.label,
    required String this.value,
  }) : _request = true,
       valueChild = null,
       labelChild = null,
       labelStyle = null,
       valueStyle = null,
       semanticsIdentifier = null;
  final bool _request;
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
      final requestStyle = Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontSize: 16, height: 21 / 16);
      final labelWidget =
          labelChild ??
          Text(
            _keepAccountOrdinalTogether(label),
            style: _request
                ? requestStyle?.copyWith(
                    color: context.colors.inkSecondary,
                    fontWeight: FontWeight.w400,
                  )
                : labelStyle ??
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
            style: _request
                ? requestStyle?.copyWith(
                    color: context.colors.ink,
                    fontWeight: FontWeight.w500,
                  )
                : valueStyle ??
                      Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: context.colors.inkSecondary,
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
                  const SizedBox(height: VaultSpace.xxs),
                  valueWidget,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_request)
                    Flexible(child: labelWidget)
                  else
                    Expanded(child: labelWidget),
                  const SizedBox(width: VaultSpace.md),
                  if (_request)
                    Expanded(child: valueWidget)
                  else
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

String _keepAccountOrdinalTogether(String value) => value.replaceAllMapped(
  RegExp(r'\bAccount ([0-9]+)\b'),
  (match) => ScreenCopy.accountNumberNonBreaking(match[1]!),
);
