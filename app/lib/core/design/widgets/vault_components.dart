import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'review_currency.dart';
import '../theme/app_theme.dart';
import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import 'vault_status_title.dart';
import 'vault_sheet.dart';
import '../motion/vault_motion.dart';
import '../../../features/signing/review/review_presentation.dart';
import '../accessibility/vault_identified_semantics.dart';
import 'vault_icon.dart';
import 'vault_toast.dart';
import 'step_scaffold.dart' show CloseButtonRound;
import '../theme/tokens.dart';

part 'vault_fact_rows.dart';
part 'vault_status_cards.dart';
part 'vault_value_text.dart';

PreferredSizeWidget vaultAppBar(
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
  if (headerTitle is PreferredSizeWidget) {
    contentHeight = headerTitle.preferredSize.height;
  }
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
  final bar = AppBar(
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
  return PreferredSize(
    preferredSize: bar.preferredSize,
    child: VaultToastAnchor(child: bar),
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
