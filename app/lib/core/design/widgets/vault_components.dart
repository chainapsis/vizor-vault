import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../review/review_format.dart' show formatZat;
import '../theme/app_theme.dart';
import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import 'vault_status_title.dart';
import 'vault_sheet.dart';
import '../motion/vault_motion.dart';
import '../../../features/signing/review/review_presentation.dart';
import '../accessibility/vault_identified_semantics.dart';
import 'badge_note.dart';
import 'vault_icon.dart';
import 'warn_mark.dart';
import 'step_scaffold.dart' show CloseButtonRound;

AppBar vaultAppBar(
  BuildContext context, {
  required Widget title,
  Widget? leading,
  Widget? trailing,
  Color? backgroundColor,
  double leadingWidth = 58,
  EdgeInsetsGeometry leadingPadding = const EdgeInsets.only(left: 10),
}) {
  final width = MediaQuery.sizeOf(context).width;
  final style = context.type.headline.copyWith(
    color: Theme.of(context).colorScheme.onSurface,
  );
  final titleWidth = (width - 2 * leadingWidth).clamp(0.0, width);
  final scaler = title is Text
      ? title.textScaler ?? MediaQuery.textScalerOf(context)
      : MediaQuery.textScalerOf(context);
  final titleHeight = scaler.scale(22);
  final headerTitle = title is Text && title.data != null
      ? Text(
          title.data!,
          key: title.key,
          style: title.style?.merge(style) ?? style,
          strutStyle: title.strutStyle,
          textAlign: TextAlign.center,
          textDirection: title.textDirection,
          locale: title.locale,
          softWrap: true,
          overflow: TextOverflow.visible,
          textScaler: scaler,
          semanticsLabel: title.semanticsLabel,
          semanticsIdentifier: title.semanticsIdentifier,
          textHeightBehavior: title.textHeightBehavior,
        )
      : title;
  var contentHeight = titleHeight;
  if (headerTitle is Text && headerTitle.data != null && titleWidth > 0) {
    final measuredStyle = MediaQuery.boldTextOf(context)
        ? headerTitle.style?.merge(const TextStyle(fontWeight: FontWeight.bold))
        : headerTitle.style;
    final painter = TextPainter(
      text: TextSpan(text: headerTitle.data, style: measuredStyle),
      textDirection: headerTitle.textDirection ?? Directionality.of(context),
      textScaler: scaler,
      textHeightBehavior: headerTitle.textHeightBehavior,
      strutStyle: headerTitle.strutStyle,
      locale: headerTitle.locale ?? Localizations.maybeLocaleOf(context),
    )..layout(maxWidth: titleWidth);
    contentHeight = painter.height;
    painter.dispose();
  }
  return AppBar(
    backgroundColor: backgroundColor,
    automaticallyImplyLeading: false,
    centerTitle: true,
    titleSpacing: 0,
    titleTextStyle: style,
    title: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: titleWidth),
      child: DefaultTextStyle.merge(style: style, child: headerTitle),
    ),
    leadingWidth: leadingWidth,
    leading: leading == null
        ? null
        : Padding(
            padding: leadingPadding,
            child: Center(
              child: SizedBox(
                width: VaultSizing.iconTarget,
                height: 50,
                child: leading,
              ),
            ),
          ),
    actions: trailing != null
        ? [trailing]
        : leading != null
        ? [SizedBox(width: leadingWidth)]
        : null,
    toolbarHeight: (contentHeight + 12).clamp(52.0, double.infinity),
  );
}

/// A header close action; the caller retains its existing owner and cleanup.
class VaultCloseButton extends StatelessWidget {
  const VaultCloseButton({
    super.key,
    required this.onPressed,
    required this.label,
    required this.identifier,
    this.padding = const EdgeInsets.only(right: 10),
  });
  final VoidCallback? onPressed;
  final String label, identifier;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: CloseButtonRound(
      identifier: identifier,
      semanticLabel: label,
      enabled: onPressed != null,
      onPressed: onPressed,
    ),
  );
}

/// Public page structure; private callers retain their own concealment owner.
class VaultPage extends StatelessWidget {
  const VaultPage({
    required this.child,
    this.verticalInset = VaultSpacing.md,
    this.maxWidth = VaultSizing.contentWidth,
    this.horizontalInset,
    super.key,
  });
  final Widget child;
  final double verticalInset;
  final double maxWidth;
  final double? horizontalInset;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: LayoutBuilder(
        builder: (context, bounds) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal:
                horizontalInset ?? VaultSpacing.pageInset(bounds.maxWidth),
            vertical: verticalInset,
          ),
          child: VaultEntryRegion(index: 1, child: child),
        ),
      ),
    ),
  );
}

class VaultSurface extends StatelessWidget {
  const VaultSurface({
    required this.child,
    this.color,
    this.padding = const EdgeInsets.all(VaultSpacing.lg),
    this.radius = VaultRadii.surface,
    super.key,
  });
  final Widget child;
  final Color? color;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) => VaultSheetScope.contains(context)
      ? child
      : DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Material(
            color: color ?? Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(radius),
            child: Builder(
              builder: (cardContext) => VaultCardPressScope(
                cardContext: cardContext,
                child: Padding(padding: padding, child: child),
              ),
            ),
          ),
        );
}

/// Vault lock artwork, decorative within an explicitly named surface.
class VaultBrandMark extends StatelessWidget {
  const VaultBrandMark({this.size = 40, super.key});
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(size * .289),
      child: Image.asset(
        'assets/marks/vault-lock.webp',
        width: size,
        height: size,
        fit: BoxFit.contain,
      ),
    ),
  );
}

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

enum VaultNoticeTone { info, caution, verified }

/// The filled caution treatment shared by the approved recovery, connection,
/// and public-recipient surfaces.
/// A warning on a page or sheet: the dashed note with its mark on the top
/// edge ([BadgeNote]), as every warning in the design is drawn.
class VaultCautionCard extends StatelessWidget {
  const VaultCautionCard({
    super.key,
    required this.text,
    this.icon = VaultGlyph.warning,
  });

  final String text;
  final VaultGlyph icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      container: true,
      child: KeyedSubtree(
        key: const ValueKey('vault-caution-card'),
        child: BadgeNote(
          text: text,
          mark: icon == VaultGlyph.warning
              ? const WarnMark(size: 24)
              : VaultIcon(icon, size: 24, color: c.warnInk),
        ),
      ),
    );
  }
}

/// A filled warning that must stay legible over a live camera image, where
/// a dashed outline would disappear into the picture.
class VaultCautionBanner extends StatelessWidget {
  const VaultCautionBanner({
    super.key,
    required this.text,
    this.icon = VaultGlyph.warning,
  });

  final String text;
  final VaultGlyph icon;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final foreground = dark
        ? AppColors.cautionInkDark
        : AppColors.cautionInkLight;
    return Semantics(
      container: true,
      child: DecoratedBox(
        key: const ValueKey('vault-caution-banner'),
        decoration: BoxDecoration(
          color: dark
              ? AppColors.cautionSurfaceDark
              : AppColors.cautionSurfaceLight,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VaultIcon(icon, size: 20, color: foreground),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  text,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: foreground,
                    fontSize: 16,
                    height: 21 / 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The one notice shape: leading rule, icon, one title and one sentence.
class VaultNotice extends StatelessWidget {
  const VaultNotice({
    required this.tone,
    required this.title,
    this.body,
    this.icon,
    this.showIcon = true,
    this.titleStyle,
    this.bodyStyle,
    super.key,
  });
  final VaultNoticeTone tone;
  final String title;
  final String? body;
  final VaultGlyph? icon;
  final bool showIcon;
  final TextStyle? titleStyle;
  final TextStyle? bodyStyle;

  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      VaultNoticeTone.info => context.secondaryText,
      VaultNoticeTone.caution => context.warningMark,
      VaultNoticeTone.verified => context.positiveMark,
    };
    final glyph =
        icon ??
        switch (tone) {
          VaultNoticeTone.info => VaultGlyph.info,
          VaultNoticeTone.caution => VaultGlyph.warning,
          VaultNoticeTone.verified => VaultGlyph.shieldCheck,
        };
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(start: BorderSide(color: color, width: 2)),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            start: 12,
            top: 2,
            bottom: 2,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showIcon) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: VaultIcon(glyph, size: 20, color: color),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style:
                          titleStyle ??
                          text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                    ),
                    if (body case final body?) ...[
                      const SizedBox(height: VaultSpacing.xxs),
                      Text(body, style: bodyStyle ?? text.bodyLarge),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One restrained mark, a direct headline, one explanation; all on one edge.
class VaultStatusBlock extends StatelessWidget {
  const VaultStatusBlock({
    required this.icon,
    required this.title,
    this.body,
    this.liveRegion = false,
    this.iconColor,
    this.badge,
    super.key,
  });
  final VaultGlyph icon;
  final String title;
  final String? body;
  final bool liveRegion;
  final Color? iconColor;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final heading = Theme.of(context).colorScheme.onSurface;
    return Semantics(
      container: true,
      liveRegion: liveRegion,
      child: VaultBodyReveal(
        identity: title,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            badge ??
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    shape: BoxShape.circle,
                  ),
                  child: VaultIcon(icon, size: 28, color: iconColor ?? heading),
                ),
            const SizedBox(height: 24),
            VaultStatusTitle(
              title,
              color: heading,
              textStyle: badge == null ? null : context.type.title,
            ),
            if (body case final body?) ...[
              const SizedBox(height: 10),
              Text(
                body,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(
                  fontSize: 16,
                  height: 24 / 16,
                  color: context.secondaryText,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Splits all eight fractional digits, retaining insignificant zeros in a
/// secondary colour without rounding or changing the native amount.
({String significant, String trailing}) splitZat(int amount) {
  if (amount < 0) throw const FormatException('Negative amount');
  final whole = amount ~/ 100000000;
  final fraction = (amount % 100000000).toString().padLeft(8, '0');
  final full = '$whole.$fraction';
  var end = full.length;
  final dot = full.indexOf('.');
  while (end > dot + 1 && full[end - 1] == '0') {
    end--;
  }
  if (end == dot + 1) end = dot;
  return (significant: full.substring(0, end), trailing: full.substring(end));
}

/// Exact amount spans without insignificant trailing zeros and with an optional unit.
List<InlineSpan> vaultAmountSpans(
  BuildContext context,
  int amount, {
  String sign = '',
  bool unit = true,
  TextStyle? unitStyle,
}) {
  final parts = splitZat(amount);
  return [
    TextSpan(text: '$sign${parts.significant}'),
    if (unit) TextSpan(text: ScreenCopy.zecNonBreakingSuffix, style: unitStyle),
  ];
}

/// An exact network amount. Semantics always read the complete canonical value.
class VaultAmountText extends StatelessWidget {
  const VaultAmountText(
    this.amount, {
    this.style,
    this.unitStyle,
    this.sign = '',
    this.unit = true,
    this.textAlign,
    this.semanticsLabel,
    super.key,
  });
  final int amount;
  final TextStyle? style;
  final TextStyle? unitStyle;
  final String sign;
  final bool unit;
  final TextAlign? textAlign;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: switch (textAlign) {
      TextAlign.end => AlignmentDirectional.centerEnd,
      TextAlign.right => Alignment.centerRight,
      TextAlign.center => Alignment.center,
      _ => AlignmentDirectional.centerStart,
    },
    child: Text.rich(
      TextSpan(
        style: (style ?? const TextStyle()).copyWith(
          fontFeatures:
              style?.fontFeatures ?? const [FontFeature.tabularFigures()],
        ),
        children: vaultAmountSpans(
          context,
          amount,
          sign: sign,
          unit: unit,
          unitStyle: unitStyle,
        ),
      ),
      textAlign: textAlign,
      softWrap: false,
      maxLines: 1,
      semanticsLabel: semanticsLabel ?? '$sign${formatZat(amount)}',
    ),
  );
}

/// A complete address or identifier in four-character groups after its
/// known human-readable address prefix. Lines break only between groups;
/// semantics read the original value. No selection or clipboard.
class VaultChunkedValue extends StatelessWidget {
  const VaultChunkedValue(
    this.value, {
    this.style,
    this.color,
    this.alternateColor,
    this.semanticsLabel,
    this.alignedColumns = false,
    this.groupBuilder,
    super.key,
  });
  final String value;
  final TextStyle? style;
  final Color? color;
  final Color? alternateColor;
  final String? semanticsLabel;
  final bool alignedColumns;
  final List<String> Function(String)? groupBuilder;

  static List<String> groups(String value) => currentReviewAddressGroups(value);

  @override
  Widget build(BuildContext context) {
    final parts = (groupBuilder ?? groups)(value);
    final primary = color ?? Theme.of(context).colorScheme.onSurface;
    final alternate = alternateColor ?? context.secondaryText;
    if (alignedColumns) {
      final face = style ?? VaultType.value;
      return Semantics(
        label: semanticsLabel ?? value,
        excludeSemantics: true,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: Colors.transparent,
            child: LayoutBuilder(
              builder: (context, bounds) {
                final measure = TextPainter(
                  textDirection: TextDirection.ltr,
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: 1,
                );
                var widest = 0.0;
                for (final group in parts) {
                  measure.text = TextSpan(text: group, style: face);
                  measure.layout();
                  widest = math.max(widest, measure.width.ceilToDouble());
                }
                measure.dispose();
                const gap = 8.0;
                final cell = math.min(bounds.maxWidth, widest);
                final columns = math.min(
                  parts.length,
                  ((bounds.maxWidth + gap) / (cell + gap)).floor().clamp(1, 6),
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var start = 0; start < parts.length; start += columns)
                      Padding(
                        padding: EdgeInsets.only(top: start == 0 ? 0 : 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (var column = 0; column < columns; column++)
                              SizedBox(
                                width: cell,
                                child: start + column >= parts.length
                                    ? null
                                    : Text(
                                        parts[start + column],
                                        style: face.copyWith(
                                          color:
                                              (start ~/ columns + column).isEven
                                              ? primary
                                              : alternate,
                                        ),
                                      ),
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text.rich(
        TextSpan(
          style: (style ?? VaultType.value),
          children: [
            for (var i = 0; i < parts.length; i++)
              TextSpan(
                text: i == parts.length - 1 ? parts[i] : '${parts[i]} ',
                style: TextStyle(color: i.isOdd ? alternate : primary),
              ),
          ],
        ),
        textAlign: TextAlign.start,
        softWrap: true,
        overflow: TextOverflow.visible,
        semanticsLabel: semanticsLabel ?? value,
      ),
    );
  }
}

enum VaultLockupSize { header, welcome }

/// The external product lockup: ronin mark and Vizor Vault. A logo, so it
/// keeps a fixed size and exposes its name through semantics.
class VaultLockup extends StatelessWidget {
  const VaultLockup({this.size = VaultLockupSize.header, super.key});
  final VaultLockupSize size;

  static const productName = ScreenCopy.productName;

  @override
  Widget build(BuildContext context) {
    final header = size == VaultLockupSize.header;
    final heading = Theme.of(context).colorScheme.onSurface;
    final base = TextStyle(
      fontFamily: VaultType.uiFamily,
      fontSize: header ? 21 : 34,
      height: 1.1,
      letterSpacing: header ? -0.3 : -1.0,
      color: heading,
    );
    return Semantics(
      label: productName,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          VaultBrandMark(size: header ? 26 : 46),
          SizedBox(width: header ? 8 : 12),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: ScreenCopy.productNameFirst,
                  style: base.copyWith(fontWeight: FontWeight.w500),
                ),
                TextSpan(
                  text: ScreenCopy.productNameSecond,
                  style: base.copyWith(
                    fontWeight: FontWeight.w400,
                    color: Theme.of(context).textTheme.bodyMedium?.color,
                  ),
                ),
              ],
            ),
            textScaler: TextScaler.noScaling,
            maxLines: 1,
            softWrap: false,
          ),
        ],
      ),
    );
  }
}

enum VaultDirection { fromWalletApp, toWalletApp }

/// Names which way a QR surface hands data, without naming a specific app.
class VaultDirectionLabel extends StatelessWidget {
  const VaultDirectionLabel(this.direction, {super.key});
  final VaultDirection direction;

  @override
  Widget build(BuildContext context) {
    final incoming = direction == VaultDirection.fromWalletApp;
    final text = incoming ? ScreenCopy.fromWalletApp : ScreenCopy.toWalletApp;
    final color = context.secondaryText;
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          VaultIcon(
            incoming ? VaultGlyph.arrowInward : VaultGlyph.arrowOutward,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text.toUpperCase(),
              style: TextStyle(
                fontFamily: VaultType.valueFamily,
                fontSize: 13,
                height: 1.3,
                letterSpacing: 0.4,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
