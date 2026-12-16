part of 'task_components.dart';

/// Compact non-secret preferences. Values wrap instead of truncating identity.
/// Keeps existing row content geometry while card ink paints on its Material.
class VaultListPressSurface extends StatelessWidget {
  const VaultListPressSurface({super.key, required this.builder});
  final Widget Function(BuildContext context, double inset) builder;
  @override
  Widget build(BuildContext context) =>
      VaultCardPressScope.maybeOf(context) == null
      ? Material(color: Colors.transparent, child: builder(context, 0))
      : builder(context, 0);
}

class VaultListRow extends StatelessWidget {
  const VaultListRow({
    super.key,
    required this.label,
    this.value,
    this.semanticsValue,
    this.valueLayoutReferences,
    this.onTap,
    this.destructive = false,
    this.showChevron,
    this.leading,
    this.trailing,
    this.semanticsIdentifier,
    this.reviewNavigation = false,
    this.settingsStyle = false,
  });
  final String label;
  final String? value;
  final String? semanticsValue;

  /// Reserves value height without rendering or exposing the reference labels.
  final List<String>? valueLayoutReferences;
  final VoidCallback? onTap;
  final bool destructive;
  final Widget? leading;
  final Widget? trailing;
  final String? semanticsIdentifier;
  final bool reviewNavigation;
  final bool settingsStyle;

  /// Retains the action marker while a temporary input fence disables the row.
  final bool? showChevron;

  @override
  Widget build(BuildContext context) {
    final content = onTap == null && showChevron == true
        ? Semantics(button: true, enabled: false, child: _content(context))
        : _content(context);
    return VaultIdentifiedSemantics(
      identifier: semanticsIdentifier,
      child: Semantics(value: semanticsValue, child: content),
    );
  }

  Widget _content(BuildContext context) => VaultListPressSurface(
    builder: (context, inset) => VaultRowPress(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: settingsStyle ? 60 : VaultSizing.iconTarget,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: inset,
            vertical: settingsStyle ? 12 : VaultSpacing.sm,
          ),
          child: LayoutBuilder(
            builder: (context, bounds) {
              final focused = VaultFocusRing.focusedOf(context);
              final hasChevron = showChevron ?? (onTap != null);
              final reservesTrailingSlot = trailing != null || hasChevron;
              final stacked = settingsStyle
                  ? _settingsValueStacks(context, bounds.maxWidth, hasChevron)
                  : VaultFactRow.stacks(context, bounds.maxWidth);
              final destructiveColor =
                  destructive &&
                      focused &&
                      Theme.of(context).brightness == Brightness.dark
                  ? VaultColors.onDestructiveButton
                  : context.plumForeground;
              final labelText = Text(
                label,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: destructive
                      ? destructiveColor
                      : !settingsStyle && onTap == null && showChevron == false
                      ? context.secondaryText
                      : Theme.of(context).colorScheme.onSurface,
                  fontSize: 16,
                  height: 22 / 16,
                  fontFamily: settingsStyle ? VaultType.uiFamily : null,
                  fontWeight: reviewNavigation || settingsStyle
                      ? FontWeight.w500
                      : FontWeight.w400,
                ),
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (leading case final leading?) ...[
                    IconTheme(
                      data: IconThemeData(
                        size: settingsStyle ? 20 : 18,
                        color: settingsStyle
                            ? destructive
                                  ? destructiveColor
                                  : Theme.of(context).colorScheme.onSurface
                            : context.secondaryText,
                      ),
                      child: leading,
                    ),
                    const SizedBox(width: VaultSpacing.sm),
                  ],
                  Expanded(
                    child: stacked && value != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              labelText,
                              const SizedBox(height: VaultSpacing.xxs),
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: _value(
                                  context,
                                  style: _valueStyle(context),
                                  textAlign: TextAlign.start,
                                ),
                              ),
                            ],
                          )
                        : labelText,
                  ),
                  if (!stacked && value != null) ...[
                    const SizedBox(width: VaultSpacing.sm),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: settingsStyle
                            ? bounds.maxWidth
                            : bounds.maxWidth / 2,
                      ),
                      child: _value(context, style: _valueStyle(context)),
                    ),
                  ],
                  if (trailing != null) ...[
                    const SizedBox(width: VaultSpacing.sm),
                    trailing!,
                  ],
                  if (reservesTrailingSlot) ...[
                    const SizedBox(width: VaultSpacing.xs),
                    SizedBox(
                      width: settingsStyle ? 20 : 16,
                      child: hasChevron
                          ? settingsStyle
                                ? VaultIcon(
                                    VaultGlyph.chevronForward,
                                    key: const ValueKey('vault-chevron'),
                                    size: 20,
                                    color: context.mutedIcon,
                                  )
                                : const _VaultChevron()
                          : null,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    ),
  );

  TextStyle? _valueStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontFamily: settingsStyle ? VaultType.uiFamily : null,
        color: settingsStyle
            ? Theme.of(context).colorScheme.onSurface
            : context.secondaryText,
        fontSize: 16,
        height: 22 / 16,
        fontWeight: settingsStyle ? FontWeight.w500 : FontWeight.w400,
      );

  bool _settingsValueStacks(BuildContext context, double width, bool chevron) {
    if (value == null) return false;
    double textWidth(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      )..layout();
      final result = painter.width;
      painter.dispose();
      return result;
    }

    final labelStyle = Theme.of(context).textTheme.bodyLarge?.copyWith(
      fontFamily: VaultType.uiFamily,
      fontSize: 16,
      height: 22 / 16,
      fontWeight: FontWeight.w500,
    );
    final occupied =
        (leading == null ? 0 : 32) +
        (trailing == null ? 0 : 48) +
        (chevron ? 28 : 0);
    return textWidth(label, labelStyle) +
            12 +
            textWidth(value!, _valueStyle(context)) >
        width - occupied;
  }

  Widget _value(
    BuildContext context, {
    TextStyle? style,
    TextAlign textAlign = TextAlign.end,
  }) {
    final text = Text(value!, textAlign: textAlign, style: style);
    final references = valueLayoutReferences;
    if (references == null) return text;
    return LayoutBuilder(
      builder: (context, bounds) {
        var height = 0.0;
        for (final reference in references) {
          final painter = TextPainter(
            text: TextSpan(
              text: reference,
              style: DefaultTextStyle.of(context).style.merge(style),
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            locale: Localizations.maybeLocaleOf(context),
          )..layout(maxWidth: bounds.maxWidth);
          height = math.max(height, painter.height);
          painter.dispose();
        }
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: text,
        );
      },
    );
  }
}

class _VaultChevron extends StatelessWidget {
  const _VaultChevron();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: VaultIcon(
      VaultGlyph.chevronRight,
      key: const ValueKey('vault-chevron'),
      size: 16,
      color: VaultColors.light.inkTertiary,
    ),
  );
}
