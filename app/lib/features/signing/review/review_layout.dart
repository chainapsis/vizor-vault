import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/review_parts.dart' show DetailsLink;
import '../../../core/design/widgets/scroll_affordance.dart';

/// Keeps the one-time caveat next to its kind title, wrapping at large text.
Widget reviewTitleWithExperimental(
  BuildContext context,
  String title, {
  double? availableWidth,
  TextStyle? titleStyle,
}) {
  final width = availableWidth ?? MediaQuery.sizeOf(context).width - 116;
  final boldText = MediaQuery.boldTextOf(context);
  final heading = (titleStyle ?? context.type.headline).copyWith(
    fontWeight: boldText ? FontWeight.bold : null,
  );
  final tagStyle = context.type.caption.copyWith(
    color: context.colors.warnInk,
    fontWeight: boldText ? FontWeight.bold : FontWeight.w600,
  );
  final scaler = MediaQuery.textScalerOf(context);
  Size measure(String text, TextStyle style, double maxWidth) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
    )..layout(maxWidth: maxWidth);
    final size = painter.size;
    painter.dispose();
    return size;
  }

  final titleSize = measure(title, heading, width);
  final tagSize = measure('Experimental', tagStyle, width - 12);
  final fits = titleSize.width + 8 + tagSize.width + 12 <= width;
  final height = fits
      ? (titleSize.height > tagSize.height + 4
            ? titleSize.height
            : tagSize.height + 4)
      : titleSize.height + 4 + tagSize.height + 4;
  return PreferredSize(
    preferredSize: Size(width, height),
    child: Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          softWrap: true,
          overflow: TextOverflow.visible,
          textScaler: scaler,
          style: heading,
        ),
        DecoratedBox(
          decoration: ShapeDecoration(
            shape: const StadiumBorder(),
            color: context.colors.warnSoft,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              'Experimental',
              softWrap: true,
              overflow: TextOverflow.visible,
              textScaler: scaler,
              style: tagStyle,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Connects kind-specific review regions to the screen's existing scroll owner.
/// The screen retains the header, approval binding and action dock.
class SigningReviewViewport extends InheritedWidget {
  const SigningReviewViewport({
    super.key,
    required this.controller,
    required this.padding,
    this.oneTimeInTitle = false,
    this.prelude,
    required super.child,
  });

  final ScrollController controller;
  final EdgeInsets padding;
  final bool oneTimeInTitle;

  /// Existing request/round progress and presentation-budget notices.
  final Widget? prelude;

  static SigningReviewViewport? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SigningReviewViewport>();

  @override
  bool updateShouldNotify(SigningReviewViewport oldWidget) =>
      controller != oldWidget.controller ||
      padding != oldWidget.padding ||
      oneTimeInTitle != oldWidget.oneTimeInTitle ||
      prelude != oldWidget.prelude;
}

/// The shared review regions. Only immutable presentation facts belong here.
class SigningReviewLayout extends StatefulWidget {
  const SigningReviewLayout({
    super.key,
    this.value,
    this.tags = const [],
    this.warnings = const [],
    required this.keyRows,
    this.details,
  });

  final Widget? value;
  final List<Widget> tags;
  final List<Widget> warnings;
  final List<Widget> keyRows;
  final Widget? details;

  @override
  State<SigningReviewLayout> createState() => _SigningReviewLayoutState();
}

class _SigningReviewLayoutState extends State<SigningReviewLayout> {
  final _pinnedValue = LayerLink();

  @override
  Widget build(BuildContext context) {
    final value = widget.value;
    final tags = widget.tags;
    final warnings = widget.warnings;
    final keyRows = widget.keyRows;
    final details = widget.details;
    final viewport = SigningReviewViewport.maybeOf(context);
    final padding = viewport?.padding ?? EdgeInsets.zero;
    Widget inset(Widget child) => Padding(
      padding: EdgeInsets.only(left: padding.left, right: padding.right),
      child: child,
    );

    return LayoutBuilder(
      builder: (context, bounds) {
        final bounded = bounds.hasBoundedHeight;
        // Keep the value visible on ordinary phones. At large text or short
        // heights, let it scroll so decision facts retain a usable viewport.
        final pinValue =
            viewport != null &&
            bounded &&
            bounds.maxHeight >= 500 &&
            MediaQuery.textScalerOf(context).scale(16) <= 22;
        return ScrollAffordance(
          controller: viewport?.controller,
          expand: bounded,
          fadeEnabled: bounded,
          topFadeHeight: 0,
          topFadeBelow: pinValue ? _pinnedValue : null,
          builder: (scroll) => !pinValue
              ? SingleChildScrollView(
                  key: viewport == null
                      ? null
                      : const ValueKey('shared-request-scroll'),
                  controller: scroll,
                  primary: false,
                  padding: padding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ?viewport?.prelude,
                      ?value,
                      ...tags,
                      ...warnings,
                      ...keyRows,
                      ?details,
                    ],
                  ),
                )
              : CustomScrollView(
                  key: const ValueKey('shared-request-scroll'),
                  controller: scroll,
                  primary: false,
                  shrinkWrap: !bounded,
                  slivers: [
                    SliverToBoxAdapter(child: SizedBox(height: padding.top)),
                    if (viewport.prelude case final prelude?)
                      SliverToBoxAdapter(child: inset(prelude)),
                    if (value case final value?)
                      PinnedHeaderSliver(
                        child: CompositedTransformTarget(
                          key: const ValueKey('review-pinned-value'),
                          link: _pinnedValue,
                          child: ColoredBox(
                            color: Theme.of(context).scaffoldBackgroundColor,
                            child: inset(value),
                          ),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: inset(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ...tags,
                            ...warnings,
                            ...keyRows,
                            ?details,
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(child: SizedBox(height: padding.bottom)),
                  ],
                ),
        );
      },
    );
  }
}

/// One 24-point gap and one quiet entry for all review kinds.
class ReviewDetailsEntry extends StatelessWidget {
  const ReviewDetailsEntry({
    super.key,
    required this.onPressed,
    this.label = ScreenCopy.transactionDetails,
    this.identifier = VaultSemanticIds.reviewTransactionDetails,
  });

  final VoidCallback onPressed;
  final String label;
  final String identifier;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24),
    child: DetailsLink(
      label: label,
      identifier: identifier,
      onPressed: onPressed,
    ),
  );
}

/// Aligns fee/change explanations with the content inset of their fact rows.
class ReviewWarningInset extends StatelessWidget {
  const ReviewWarningInset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: VaultSpacing.md),
    child: child,
  );
}
