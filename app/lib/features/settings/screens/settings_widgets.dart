part of 'settings_screen.dart';

class _Section extends StatelessWidget {
  const _Section({required this.children, this.label});
  final List<Widget> children;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final radius = BorderRadius.circular(VaultRadius.card);
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 10),
            child: Semantics(
              header: true,
              child: Text(
                label!,
                style: t.callout.copyWith(color: c.inkSecondary),
              ),
            ),
          ),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(borderRadius: radius),
            shadows: VaultShadows.raised(c),
          ),
          child: ClipRSuperellipse(
            borderRadius: radius,
            child: Column(
              children: [
                for (final (i, child) in children.indexed) ...[
                  if (i != 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: SizedBox(
                        width: double.infinity,
                        height: .5,
                        child: ColoredBox(color: c.hairline),
                      ),
                    ),
                  child,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.loading,
    required this.name,
    required this.detail,
    required this.shortId,
    required this.avatar,
    required this.avatarSize,
    required this.nameIsNotice,
    required this.onPressed,
  });
  final bool loading;
  final String name, detail;
  final String? shortId;
  final AccountAvatar? avatar;
  final double avatarSize;
  final bool nameIsNotice;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    if (loading) {
      return Semantics(
        identifier: VaultSemanticIds.settingsName,
        label: ShellCopy.loading,
        enabled: false,
        container: true,
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: ShapeDecoration(
            color: c.surface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VaultRadius.card),
            ),
            shadows: VaultShadows.raised(c),
          ),
          child: Row(
            children: [
              Container(
                width: avatarSize,
                height: avatarSize,
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FractionallySizedBox(
                      widthFactor: .6,
                      child: ColoredBox(
                        color: c.surfaceSunken,
                        child: const SizedBox(height: 20),
                      ),
                    ),
                    const SizedBox(height: 6),
                    FractionallySizedBox(
                      widthFactor: .4,
                      child: ColoredBox(
                        color: c.surfaceSunken,
                        child: const SizedBox(height: 14),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Pressable(
      identifier: VaultSemanticIds.settingsName,
      semanticLabel: [
        name,
        if (shortId case final id?)
          l10n.vaultIdSpoken(id.replaceAll(' ', '').split('').join(' ')),
        detail,
        if (avatar case final picture?) picture.label,
      ].join(vaultLanguage.sentenceEnd),
      scale: .98,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        padding: const EdgeInsets.all(18),
        decoration: ShapeDecoration(
          color: pressed ? c.surfaceSunken : c.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(VaultRadius.card),
          ),
          shadows: VaultShadows.raised(c),
        ),
        child: Row(
          children: [
            AccountAvatarImage(avatar: avatar, size: avatarSize),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: nameIsNotice ? null : 2,
                    overflow: nameIsNotice ? null : TextOverflow.ellipsis,
                    style: t.title2.copyWith(color: c.ink),
                  ),
                  const SizedBox(height: 2),
                  Swap(
                    duration: VaultMotion.reduced(context)
                        ? Duration.zero
                        : VaultMotion.disclosure,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      shortId ?? detail,
                      key: ValueKey(shortId ?? detail),
                      style: t.callout.copyWith(
                        color: c.inkSecondary,
                        fontFeatures: shortId == null
                            ? null
                            : const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            SizedBox.square(
              dimension: 24,
              child: Icon(
                VaultIcons.chevronRight,
                size: 24,
                color: c.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.title,
    this.identifier,
    this.icon,
    this.glyph,
    this.value,
    this.keepTitleOnOneLine = false,
    this.iconColor,
    this.titleColor,
    this.pressedTitleColor,
    this.valueColor,
    this.pressedValueColor,
    this.valueMark,
    this.valueWeight,
    this.chevron = true,
    this.onPressed,
    this.onDisabledPressed,
    this.disabledReason,
    this.valueIdentity,
    this.focusNode,
    this.keepFocusWhenDisabled = false,
  });
  final String title;
  final FocusNode? focusNode;
  final bool keepFocusWhenDisabled;
  final String? identifier;
  final IconData? icon;

  /// Vizor's own artwork, where the symbol font has no match.
  final VaultGlyph? glyph;
  final String? value;
  static const valueMaxWidth = 132.0;
  final bool keepTitleOnOneLine;
  final Color? iconColor;
  final Color? titleColor;
  final Color? pressedTitleColor;
  final Color? valueColor;
  final Color? pressedValueColor;
  final Widget? valueMark;
  final FontWeight? valueWeight;
  final bool chevron;
  final VoidCallback? onPressed;
  final VoidCallback? onDisabledPressed;
  final String? disabledReason;
  final Object? valueIdentity;

  @override
  Widget build(BuildContext context) {
    final row = AnimatedOpacity(
      opacity: onPressed == null && disabledReason != null ? .4 : 1,
      duration: VaultMotion.reduced(context)
          ? Duration.zero
          : VaultMotion.disclosure,
      curve: VaultMotion.easeOut,
      child: KeyedSubtree(
        key: ValueKey(valueIdentity),
        child: _buildRow(context),
      ),
    );
    final explainsDisabled = onPressed == null && onDisabledPressed != null;
    return Semantics(
      identifier: explainsDisabled ? identifier : null,
      label: explainsDisabled ? title : null,
      hint: explainsDisabled ? disabledReason : null,
      button: explainsDisabled ? true : null,
      enabled: explainsDisabled ? false : null,
      onTap: explainsDisabled ? onDisabledPressed : null,
      excludeSemantics: explainsDisabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: explainsDisabled ? onDisabledPressed : null,
        child: row,
      ),
    );
  }

  Widget _buildRow(BuildContext context) {
    final controlIdentifier = onPressed == null && onDisabledPressed != null
        ? null
        : identifier;
    final c = context.colors;
    final t = context.type;
    return Pressable(
      identifier: controlIdentifier,
      focusNode: focusNode,
      keepFocusWhenDisabled: keepFocusWhenDisabled,
      semanticLabel: switch (value) {
        null => title,
        final value => l10n.labelValue(title, value),
      },
      scale: 1,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: TickerMode.valuesOf(context).enabled
            ? VaultMotion.press
            : Duration.zero,
        curve: VaultMotion.easeOut,
        color: pressed ? c.surfaceSunken : c.surface,
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: LayoutBuilder(
          builder: (context, outer) {
            final leading = icon == null && glyph == null
                ? null
                : SizedBox(
                    width: 26,
                    child: glyph == null
                        ? Icon(icon, size: 24, color: iconColor ?? c.ink)
                        : VaultIcon(glyph!, color: iconColor ?? c.ink),
                  );
            final trailing = chevron
                ? Icon(VaultIcons.chevronRight, size: 24, color: c.inkSecondary)
                : null;
            var longest = 0.0;
            for (final word in layoutWords(title)) {
              final painter = TextPainter(
                text: TextSpan(
                  text: word,
                  style: t.callout.copyWith(
                    fontWeight: MediaQuery.boldTextOf(context)
                        ? FontWeight.bold
                        : FontWeight.w500,
                  ),
                ),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
              )..layout();
              if (painter.width > longest) longest = painter.width;
              painter.dispose();
            }
            final narrow =
                longest >
                outer.maxWidth -
                    (leading == null ? 0 : 40) -
                    (trailing == null ? 0 : 30);
            final content = LayoutBuilder(
              builder: (context, box) {
                final titleStyle = t.callout.copyWith(
                  fontWeight: FontWeight.w500,
                  color:
                      (pressed ? pressedTitleColor : null) ??
                      titleColor ??
                      c.ink,
                );
                final valueStyle = t.callout.copyWith(
                  fontWeight: valueWeight,
                  color:
                      (pressed ? pressedValueColor : null) ??
                      valueColor ??
                      c.inkSecondary,
                );
                double widthOf(String text, TextStyle style) {
                  final painter = TextPainter(
                    text: TextSpan(
                      text: text,
                      style: style.copyWith(
                        fontWeight: MediaQuery.boldTextOf(context)
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                    textScaler: MediaQuery.textScalerOf(context),
                    textDirection: Directionality.of(context),
                  )..layout();
                  final width = painter.width;
                  painter.dispose();
                  return width;
                }

                final titleText = Text(
                  title,
                  key: ValueKey(title),
                  style: titleStyle,
                );
                final Widget label = titleText;
                final text = value;
                if (text == null) return label;
                final markWidth = valueMark == null ? 0.0 : 26.0;
                final naturalValue = widthOf(text, valueStyle) + markWidth;
                final preserveTitle =
                    keepTitleOnOneLine &&
                    MediaQuery.textScalerOf(context).scale(16) <= 20;
                final valueBudget = preserveTitle
                    ? (box.maxWidth - widthOf(title, titleStyle) - 12).clamp(
                        0.0,
                        valueMaxWidth,
                      )
                    : valueMaxWidth;
                final valueWidth = naturalValue.clamp(0.0, valueBudget);
                final longestValueWord = layoutWords(text)
                    .map((word) => widthOf(word, valueStyle))
                    .fold(0.0, (a, b) => a > b ? a : b);
                final titleWidth = box.maxWidth - valueWidth - 12;
                final largestWord = layoutWords(title)
                    .map((word) => widthOf(word, titleStyle))
                    .fold(0.0, (a, b) => a > b ? a : b);
                final stacked =
                    (preserveTitle && valueBudget < longestValueWord) ||
                    titleWidth < largestWord ||
                    (MediaQuery.textScalerOf(context).scale(16) > 20 &&
                        widthOf(title, titleStyle) + naturalValue + 12 >
                            box.maxWidth);
                Widget valueView() => Swap(
                  alignment: stacked
                      ? AlignmentDirectional.centerStart
                      : AlignmentDirectional.centerEnd,
                  child: Row(
                    key: ValueKey((text, valueColor)),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (valueMark != null) ...[
                        ExcludeSemantics(child: valueMark!),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          text,
                          textAlign: stacked ? TextAlign.start : TextAlign.end,
                          style: valueStyle,
                        ),
                      ),
                    ],
                  ),
                );
                if (stacked) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [label, const SizedBox(height: 8), valueView()],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: label),
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: valueBudget),
                      child: valueView(),
                    ),
                  ],
                );
              },
            );
            if (narrow) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [?leading, const Spacer(), ?trailing]),
                  const SizedBox(height: 8),
                  content,
                ],
              );
            }
            return Row(
              children: [
                if (leading != null) ...[leading, const SizedBox(width: 14)],
                Expanded(child: content),
                if (trailing != null) ...[const SizedBox(width: 6), trailing],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _PreferenceNotice extends StatelessWidget {
  const _PreferenceNotice({required this.text, this.danger = false});
  final String text;
  final bool danger;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
    child: Semantics(
      liveRegion: true,
      child: Text(
        text,
        style: context.type.callout.copyWith(
          color: danger ? context.colors.dangerGlint : null,
        ),
      ),
    ),
  );
}

class _BoolRow extends StatelessWidget {
  const _BoolRow({
    required this.icon,
    required this.title,
    required this.identifier,
    required this.value,
    required this.onChanged,
    required this.available,
    this.iconColor,
    this.detail,
    this.changing = false,
    this.temporarilyBusy = false,
  });
  final IconData icon;
  final String title;
  final String? detail;
  final bool changing, temporarilyBusy;
  final String identifier;
  final bool value, available;
  final ValueChanged<bool>? onChanged;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final unavailable =
        onChanged == null && !available && !changing && !temporarilyBusy;
    final row = Opacity(
      opacity: unavailable ? .4 : 1,
      child: _buildRow(context),
    );
    return row;
  }

  Widget _buildRow(BuildContext context) {
    final c = context.colors;
    final changed = onChanged;
    final labelColor = available ? c.ink : c.inkSecondary;
    final flip = changed == null
        ? null
        : (bool next) {
            Haptics.toggle();
            changed(next);
          };
    return Semantics(
      identifier: identifier,
      label: title,
      hint: detail,
      toggled: value,
      enabled: flip != null,
      onTap: flip == null ? null : () => flip(!value),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: flip == null ? null : () => flip(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
            child: LayoutBuilder(
              builder: (context, box) {
                final style = context.type.callout;
                final scaler = MediaQuery.textScalerOf(context);
                var widestWord = 0.0;
                for (final word in layoutWords([title, ?detail].join(' '))) {
                  final painter = TextPainter(
                    text: TextSpan(text: word, style: style),
                    textScaler: scaler,
                    textDirection: Directionality.of(context),
                  )..layout();
                  if (painter.width > widestWord) widestWord = painter.width;
                  painter.dispose();
                }
                // Current Material3 adaptive control: 60pt width plus 4pt padding per side.
                final stacked = widestWord > box.maxWidth - 26 - 14 - 10 - 68;
                final control = VaultSettingsToggle(
                  value: value,
                  available: available,
                  onChanged: flip,
                  changing: changing,
                );
                final label = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: style.copyWith(
                        fontWeight: FontWeight.w500,
                        color: labelColor,
                      ),
                    ),
                    if (detail case final subtitle?)
                      Text(
                        subtitle,
                        style: style.copyWith(color: c.inkSecondary),
                      ),
                    if (stacked) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: control,
                      ),
                    ],
                  ],
                );
                return Row(
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.center,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(
                        top: stacked
                            ? ((scaler.scale(22) - 24) / 2).clamp(
                                0,
                                double.infinity,
                              )
                            : 0,
                      ),
                      child: SizedBox(
                        width: 26,
                        child: Icon(
                          icon,
                          size: 24,
                          color: iconColor ?? labelColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(child: label),
                    if (!stacked) ...[const SizedBox(width: 10), control],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
