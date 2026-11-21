import 'package:material_ui/material_ui.dart';

import '../data/review.dart' show formatZat;
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'vault_status_title.dart';
import 'vault_sheet.dart';
import 'vault_motion.dart';
import 'review_presentation.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';

AppBar vaultAppBar(
  BuildContext context, {
  required Widget title,
  Widget? leading,
  Widget? trailing,
}) {
  final width = MediaQuery.sizeOf(context).width;
  final style = VaultType.topBar.copyWith(
    color: Theme.of(context).colorScheme.onSurface,
  );
  final titleWidth = (width - 136).clamp(0.0, width);
  final scaler = title is Text
      ? title.textScaler ?? MediaQuery.textScalerOf(context)
      : MediaQuery.textScalerOf(context);
  final titleHeight = scaler.scale(26);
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
          textScaler: title.textScaler,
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
    automaticallyImplyLeading: false,
    centerTitle: true,
    titleSpacing: 0,
    titleTextStyle: style,
    title: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: titleWidth),
      child: DefaultTextStyle.merge(style: style, child: headerTitle),
    ),
    leadingWidth: 68,
    leading: leading == null
        ? null
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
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
        ? const [SizedBox(width: 68)]
        : null,
    toolbarHeight: (contentHeight + 24).clamp(74.0, double.infinity),
  );
}

/// A header close action; the caller retains its existing owner and cleanup.
class VaultCloseButton extends StatelessWidget {
  const VaultCloseButton({
    super.key,
    required this.onPressed,
    required this.label,
    required this.identifier,
  });
  final VoidCallback? onPressed;
  final String label, identifier;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 16),
    child: VaultIdentifiedSemantics(
      identifier: identifier,
      child: Semantics(
        label: label,
        button: true,
        enabled: onPressed != null,
        onTap: onPressed,
        excludeSemantics: true,
        child: SizedBox.square(
          dimension: 44,
          child: IconButton(
            tooltip: label,
            onPressed: onPressed,
            icon: const VaultIcon(VaultGlyph.close, size: 20),
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(44),
              maximumSize: const Size.square(44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: Colors.transparent,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Public page structure; private callers retain their own concealment owner.
class VaultPage extends StatelessWidget {
  const VaultPage({
    required this.child,
    this.verticalInset = VaultSpacing.md,
    super.key,
  });
  final Widget child;
  final double verticalInset;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: VaultSizing.contentWidth),
      child: LayoutBuilder(
        builder: (context, bounds) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: VaultSpacing.pageInset(bounds.maxWidth),
            vertical: verticalInset,
          ),
          child: child,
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
            boxShadow: VaultDraftSurface.shadows,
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

class _RoninPainter extends CustomPainter {
  const _RoninPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 240, size.height / 280);
    final ink = Paint()..color = color;
    canvas.drawPath(
      Path()
        ..moveTo(24, 92)
        ..cubicTo(51, 73, 83, 39, 92, 28)
        ..cubicTo(97, 23, 102, 27, 109, 27)
        ..lineTo(184, 47)
        ..lineTo(215, 49)
        ..lineTo(206, 55)
        ..lineTo(36, 94)
        ..lineTo(43, 88)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(99, 104)
        ..lineTo(135, 83)
        ..lineTo(131, 105)
        ..cubicTo(119, 129, 114, 130, 105, 114)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(144, 94)
        ..cubicTo(164, 113, 170, 149, 164, 179)
        ..lineTo(156, 173)
        ..lineTo(148, 148)
        ..cubicTo(145, 185, 156, 222, 191, 247)
        ..lineTo(202, 252)
        ..cubicTo(153, 243, 125, 206, 134, 169)
        ..cubicTo(127, 193, 148, 226, 172, 251)
        ..cubicTo(150, 253, 122, 250, 102, 242)
        ..cubicTo(67, 224, 69, 188, 84, 161)
        ..cubicTo(92, 142, 97, 124, 114, 118)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(162, 186)
        ..lineTo(193, 169)
        ..lineTo(203, 188)
        ..lineTo(173, 207)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(77, 217)
        ..lineTo(83, 231)
        ..lineTo(91, 240)
        ..lineTo(86, 237)
        ..lineTo(99, 250)
        ..lineTo(87, 243)
        ..close()
        ..moveTo(183, 243)
        ..lineTo(207, 255)
        ..lineTo(192, 252)
        ..lineTo(203, 257)
        ..lineTo(181, 249)
        ..close(),
      ink,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RoninPainter old) => color != old.color;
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
    final dark = Theme.of(context).brightness == Brightness.dark;
    final foreground = dark
        ? AppColors.cautionInkDark
        : AppColors.cautionInkLight;
    return Semantics(
      container: true,
      child: DecoratedBox(
        key: const ValueKey('vault-caution-card'),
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
    super.key,
  });
  final VaultGlyph icon;
  final String title;
  final String? body;
  final bool liveRegion;
  final Color? iconColor;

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
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                shape: BoxShape.circle,
                boxShadow: VaultDraftSurface.shadows,
              ),
              child: VaultIcon(icon, size: 28, color: iconColor ?? heading),
            ),
            const SizedBox(height: 24),
            VaultStatusTitle(title, color: heading),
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
    super.key,
  });
  final String value;
  final TextStyle? style;
  final Color? color;
  final Color? alternateColor;
  final String? semanticsLabel;

  static List<String> groups(String value) => reviewAddressGroups(value);

  @override
  Widget build(BuildContext context) {
    final parts = groups(value);
    final primary = color ?? Theme.of(context).colorScheme.onSurface;
    final alternate = alternateColor ?? context.secondaryText;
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

/// A decorative task mark; the task heading supplies its accessible name.
class VaultZcashSeal extends StatelessWidget {
  const VaultZcashSeal({super.key});

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/marks/zcash-seal.webp',
    width: 56,
    height: 56,
    color: Theme.of(context).textTheme.headlineSmall?.color,
    excludeFromSemantics: true,
  );
}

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

/// The crimson seal shown once when this phone has signed. It never means
/// sent or confirmed. Decorative: the adjacent headline carries the meaning.
class VaultSeal extends StatefulWidget {
  const VaultSeal({this.size = 88, super.key});
  final double size;

  @override
  State<VaultSeal> createState() => _VaultSealState();
}

class _VaultSealState extends State<VaultSeal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _stamp = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
  );
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (VaultMotion.reduced(context)) {
      _stamp.value = 1;
    } else {
      _stamp.forward();
    }
  }

  @override
  void dispose() {
    _stamp.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final painter = _SealPainter(context.seal, context.onSeal);
    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: _stamp,
        builder: (context, child) {
          final t = Curves.easeOutBack.transform(_stamp.value);
          final opacity = (_stamp.value * 2).clamp(0.0, 1.0);
          return Opacity(
            opacity: opacity,
            child: Transform.rotate(
              angle: -0.07,
              child: Transform.scale(scale: 1.25 - 0.25 * t, child: child),
            ),
          );
        },
        child: CustomPaint(size: Size.square(widget.size), painter: painter),
      ),
    );
  }
}

class _SealPainter extends CustomPainter {
  const _SealPainter(this.seal, this.onSeal);
  final Color seal;
  final Color onSeal;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final outer = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(w * 0.19),
    );
    canvas.drawRRect(outer, Paint()..color = seal);
    final inset = w * 0.085;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(inset, inset, w - inset * 2, w - inset * 2),
        Radius.circular(w * 0.12),
      ),
      Paint()
        ..color = onSeal
        ..style = PaintingStyle.stroke
        ..strokeWidth = (w * 0.02).clamp(1.5, 3.0),
    );
    final markWidth = w * 0.5;
    final markHeight = markWidth * 280 / 240;
    canvas.save();
    canvas.translate((w - markWidth) / 2, (w - markHeight) / 2);
    _RoninPainter(onSeal).paint(canvas, Size(markWidth, markHeight));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SealPainter old) =>
      seal != old.seal || onSeal != old.onSeal;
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
