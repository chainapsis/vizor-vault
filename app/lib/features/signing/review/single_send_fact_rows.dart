part of 'spend_review_details.dart';

class _SingleSendFactRow extends StatelessWidget {
  const _SingleSendFactRow({
    super.key,
    required this.label,
    this.amount,
    this.value,
    this.sign = '',
    this.strong = false,
    this.divider = true,
  }) : assert(amount != null || value != null);

  final String label;
  final int? amount;
  final String? value;
  final String sign;
  final bool strong;
  final bool divider;

  @override
  Widget build(BuildContext context) => _SingleSendRow(
    label: label,
    strong: strong,
    divider: divider,
    value: amount != null
        ? VaultAmountText(
            amount!,
            sign: sign,
            textAlign: TextAlign.end,
            style: VaultType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
            ),
          )
        : Text(
            value!,
            textAlign: TextAlign.end,
            style: VaultType.value.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 14,
              height: 22 / 14,
              fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
            ),
          ),
  );
}

class _SingleSendRow extends StatelessWidget {
  const _SingleSendRow({
    super.key,
    required this.label,
    required this.value,
    this.strong = false,
    this.divider = true,
    this.minHeight = 48,
  });

  final String label;
  final Widget value;
  final bool strong;
  final bool divider;
  final double minHeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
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
      final stacked = VaultFactRow.stacks(context, bounds.maxWidth);
      return Container(
        constraints: BoxConstraints(minHeight: minHeight),
        decoration: divider
            ? BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: Theme.of(context).dividerColor),
                ),
              )
            : null,
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  labelWidget,
                  const SizedBox(height: VaultSpacing.xxs),
                  value,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: labelWidget),
                  const SizedBox(width: VaultSpacing.sm),
                  value,
                ],
              ),
      );
    },
  );
}

class _SingleSendPoolLabel extends StatelessWidget {
  const _SingleSendPoolLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: context.secondaryText,
        fontSize: 16,
        height: 18 / 16,
      ),
    ),
  );
}

class _SingleSendNote extends StatelessWidget {
  const _SingleSendNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: context.secondaryText,
        fontSize: 16,
        height: 19 / 16,
      ),
    ),
  );
}
