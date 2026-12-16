import '../../../core/design/widgets/review_currency.dart';

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/vault_components.dart';
import 'review_presentation.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/review_parts.dart' show AmountHero;

/// Decorative progress only: it never grants approval or touches native owners.
class ReviewMotion extends InheritedWidget {
  const ReviewMotion({super.key, required this.progress, required super.child});
  final ValueNotifier<double> progress;
  static ValueNotifier<double>? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReviewMotion>()?.progress;
  @override
  bool updateShouldNotify(ReviewMotion oldWidget) =>
      progress != oldWidget.progress;
}

/// Presents the native fee warning without interpreting fee policy in Dart.
class NetworkFeeWarning extends StatelessWidget {
  const NetworkFeeWarning({super.key});

  @override
  Widget build(BuildContext context) => _InlineReviewWarning(
    text: ScreenCopy.feeAboveStandardWarning,
    style: Theme.of(context).textTheme.bodyLarge
        ?.copyWith(color: context.secondaryText),
  );
}

/// Presents the native-verified change-index warning without reproducing
/// threshold or transaction-graph policy in Dart.
class ChangeIndexUnusualWarning extends StatelessWidget {
  const ChangeIndexUnusualWarning({super.key});

  @override
  Widget build(BuildContext context) => _InlineReviewWarning(
    text: ScreenCopy.changeIndexUnusualWarning,
    style: Theme.of(context).textTheme.bodyLarge
        ?.copyWith(color: context.secondaryText),
  );
}

/// A fact and its warning share one card child and therefore one divider edge.
class ReviewFactWithWarning extends StatelessWidget {
  const ReviewFactWithWarning({
    super.key,
    required this.fact,
    this.warning,
    this.warningPadding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final Widget fact;
  final Widget? warning;
  final EdgeInsetsGeometry warningPadding;

  @override
  Widget build(BuildContext context) => warning == null
      ? fact
      : Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            fact,
            Padding(padding: warningPadding, child: warning!),
          ],
        );
}

/// Centers the small mark on the first line, independent of later wrapping.
class _InlineReviewWarning extends StatelessWidget {
  const _InlineReviewWarning({required this.text, required this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    const iconSize = 14.0;
    final scaler = MediaQuery.textScalerOf(context);
    final iconHeight = IconTheme.of(context).applyTextScaling == true
        ? scaler.scale(iconSize)
        : iconSize;
    final inheritedStyle = DefaultTextStyle.of(context).style.merge(style);
    final effectiveStyle = MediaQuery.boldTextOf(context)
        ? inheritedStyle.copyWith(fontWeight: FontWeight.bold)
        : inheritedStyle;
    final painter = TextPainter(
      text: TextSpan(text: 'Hg', style: effectiveStyle),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final lineHeight = painter.computeLineMetrics().first.height;
    painter.dispose();
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(
                top: math.max(0, (lineHeight - iconHeight) / 2),
              ),
              child: ExcludeSemantics(
                child: VaultIcon(
                  VaultGlyph.warning,
                  size: iconSize,
                  color: context.warningMark,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(child: Text(text, style: style)),
          ],
        ),
      ),
    );
  }
}

class ReviewActionAmount extends StatelessWidget {
  const ReviewActionAmount({
    super.key,
    required this.action,
    required this.amountZat,
    this.eyebrowStyle,
    this.uniformDenomination = false,
    this.centered = false,
    this.caption,
    this.verticalPadding = 44,
  });
  final String action;
  final int amountZat;
  final TextStyle? eyebrowStyle;
  final bool uniformDenomination, centered;
  final String? caption;
  final double verticalPadding;
  @override
  Widget build(BuildContext context) {
    if (centered) {
      return Semantics(
        key: const ValueKey('review-action-amount'),
        label: [
          ScreenCopy.actionAmount(
            action,
            ReviewCurrency.amount(context, amountZat),
          ),
          ?caption,
        ].join('\n'),
        excludeSemantics: true,
        child: KeyedSubtree(
          key: const ValueKey('review-headline-number'),
          child: AmountHero(
            amount: formatReviewZecAmount(amountZat),
            unit: ReviewCurrency.of(context),
            caption: caption,
            verticalPadding: verticalPadding,
          ),
        ),
      );
    }
    return Semantics(
      key: const ValueKey('review-action-amount'),
      label: ScreenCopy.actionAmount(
        action,
        ReviewCurrency.amount(context, amountZat),
      ),
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, bounds) {
          TextStyle effectiveStyle(TextStyle style) {
            final inherited = DefaultTextStyle.of(context).style.merge(style);
            return MediaQuery.boldTextOf(context)
                ? inherited.copyWith(fontWeight: FontWeight.bold)
                : inherited;
          }

          final figureStyle = VaultType.amount;
          final style = effectiveStyle(
            figureStyle.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
            ),
          );
          final actionStyle = effectiveStyle(
            eyebrowStyle ?? Theme.of(context).textTheme.labelLarge!,
          );
          final scaler = MediaQuery.textScalerOf(context);
          final full = formatReviewZecAmount(amountZat);
          final unitStyle = effectiveStyle(
            uniformDenomination
                ? figureStyle
                : Theme.of(context).textTheme.titleMedium!,
          ).copyWith(color: Theme.of(context).colorScheme.onSurface);
          final preferredSize = style.fontSize!;
          final preferredRendered = scaler.scale(preferredSize);
          final minimumRendered = math.min(25.5, preferredRendered);
          double logicalSize(double rendered) {
            var low = 0.0;
            var high = preferredSize;
            for (var step = 0; step < 24; step++) {
              final middle = (low + high) / 2;
              if (scaler.scale(middle) < rendered) {
                low = middle;
              } else {
                high = middle;
              }
            }
            return high;
          }

          TextStyle fittedUnitStyle(double size) => unitStyle.copyWith(
            fontSize: logicalSize(
              math.min(
                scaler.scale(unitStyle.fontSize!),
                scaler.scale(size) * (uniformDenomination ? 1 : .6),
              ),
            ),
          );
          InlineSpan amountSpan(double size, {required bool unit}) => TextSpan(
            style: style.copyWith(fontSize: size),
            children: [
              TextSpan(text: full),
              if (unit)
                TextSpan(
                  text: ' ${ReviewCurrency.of(context)}',
                  style: fittedUnitStyle(size),
                ),
            ],
          );
          double width(double size, {required bool unit}) {
            final painter = TextPainter(
              text: amountSpan(size, unit: unit),
              textDirection: TextDirection.ltr,
              textScaler: scaler,
            )..layout();
            final result = painter.width;
            painter.dispose();
            return result;
          }

          double? fittingSize({required bool unit}) {
            for (
              var rendered = preferredRendered;
              rendered > minimumRendered;
              rendered -= 2
            ) {
              final size = logicalSize(rendered);
              if (width(size, unit: unit) <= bounds.maxWidth) return size;
            }
            final size = logicalSize(minimumRendered);
            return width(size, unit: unit) <= bounds.maxWidth ? size : null;
          }

          final inlineSize = fittingSize(unit: true);
          final size =
              inlineSize ??
              fittingSize(unit: false) ??
              logicalSize(minimumRendered);
          Widget exactAmount(bool unit) => Text.rich(
            amountSpan(size, unit: unit),
            textAlign: TextAlign.start,
            softWrap: false,
            maxLines: 1,
            overflow: TextOverflow.visible,
          );
          final amount = uniformDenomination && inlineSize == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    exactAmount(false),
                    Text(
                      ReviewCurrency.of(context),
                      style: fittedUnitStyle(size),
                    ),
                  ],
                )
              : exactAmount(true);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(action, style: actionStyle),
              const SizedBox(height: VaultSpacing.xxs),
              KeyedSubtree(
                key: const ValueKey('review-headline-number'),
                child: amount,
              ),
            ],
          );
        },
      ),
    );
  }
}

// Current amount geometry for native review types absent from the prototype.
class CurrentReviewActionAmount extends StatelessWidget {
  const CurrentReviewActionAmount({
    super.key,
    required this.action,
    required this.amountZat,
    this.eyebrowStyle,
    this.uniformDenomination = false,
    this.centered = false,
    this.centeredFigureSize = 44,
  });
  final String action;
  final int amountZat;
  final TextStyle? eyebrowStyle;
  final bool uniformDenomination, centered;
  final double centeredFigureSize;
  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('review-action-amount'),
    label: ScreenCopy.actionAmount(
      action,
      ReviewCurrency.amount(context, amountZat),
    ),
    excludeSemantics: true,
    child: LayoutBuilder(
      builder: (context, bounds) {
        TextStyle effectiveStyle(TextStyle style) {
          final inherited = DefaultTextStyle.of(context).style.merge(style);
          return MediaQuery.boldTextOf(context)
              ? inherited.copyWith(fontWeight: FontWeight.bold)
              : inherited;
        }

        final figureStyle = centered
            ? context.type.display.copyWith(
                fontSize: centeredFigureSize,
                height: 50 / 44,
                fontFeatures: VaultType.liningFigures,
              )
            : VaultType.amount;
        final style = effectiveStyle(
          figureStyle.copyWith(color: Theme.of(context).colorScheme.onSurface),
        );
        final actionStyle = effectiveStyle(
          eyebrowStyle ?? Theme.of(context).textTheme.labelLarge!,
        );
        final scaler = MediaQuery.textScalerOf(context);
        final full = formatReviewZecAmount(amountZat);
        final unitStyle = effectiveStyle(
          uniformDenomination
              ? figureStyle
              : centered
              ? context.type.title2
              : Theme.of(context).textTheme.titleMedium!,
        ).copyWith(color: Theme.of(context).colorScheme.onSurface);
        final preferredSize = style.fontSize!;
        final preferredRendered = scaler.scale(preferredSize);
        final minimumRendered = math.min(25.5, preferredRendered);
        double logicalSize(double rendered) {
          var low = 0.0;
          var high = preferredSize;
          for (var step = 0; step < 24; step++) {
            final middle = (low + high) / 2;
            if (scaler.scale(middle) < rendered) {
              low = middle;
            } else {
              high = middle;
            }
          }
          return high;
        }

        TextStyle fittedUnitStyle(double size) => unitStyle.copyWith(
          fontSize: logicalSize(
            math.min(
              scaler.scale(unitStyle.fontSize!),
              scaler.scale(size) * (uniformDenomination ? 1 : .6),
            ),
          ),
        );
        InlineSpan amountSpan(double size, {required bool unit}) => TextSpan(
          style: style.copyWith(fontSize: size),
          children: [
            TextSpan(text: full),
            if (unit)
              TextSpan(
                text: ' ${ReviewCurrency.of(context)}',
                style: fittedUnitStyle(size),
              ),
          ],
        );
        double width(double size, {required bool unit}) {
          final painter = TextPainter(
            text: amountSpan(size, unit: unit),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
          )..layout();
          final result = painter.width;
          painter.dispose();
          return result;
        }

        double? fittingSize({required bool unit}) {
          for (
            var rendered = preferredRendered;
            rendered > minimumRendered;
            rendered -= 2
          ) {
            final size = logicalSize(rendered);
            if (width(size, unit: unit) <= bounds.maxWidth) return size;
          }
          final size = logicalSize(minimumRendered);
          return width(size, unit: unit) <= bounds.maxWidth ? size : null;
        }

        final inlineSize = fittingSize(unit: true);
        final size =
            inlineSize ??
            fittingSize(unit: false) ??
            logicalSize(minimumRendered);
        Widget exactAmount(bool unit) => Text.rich(
          amountSpan(size, unit: unit),
          textAlign: centered ? TextAlign.center : TextAlign.start,
          softWrap: false,
          maxLines: 1,
          overflow: TextOverflow.visible,
        );
        final amount = (uniformDenomination || centered) && inlineSize == null
            ? Column(
                crossAxisAlignment: centered
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  exactAmount(false),
                  Text(
                    ReviewCurrency.of(context),
                    style: fittedUnitStyle(size),
                  ),
                ],
              )
            : exactAmount(true);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!centered) ...[
              Text(action, style: actionStyle),
              const SizedBox(height: VaultSpacing.xxs),
            ],
            KeyedSubtree(
              key: const ValueKey('review-headline-number'),
              child: amount,
            ),
          ],
        );
      },
    ),
  );
}

@immutable
class ReviewRouteNode {
  const ReviewRouteNode({
    required this.label,
    this.pool,
    this.poolSemanticsLabel,
    this.addressSourceLabel,
  });
  final String label;
  final String? pool;
  final String? poolSemanticsLabel;
  final String? addressSourceLabel;
}

/// Pool tags come from the verified projection, never an address prefix.
class ReviewRoute extends StatelessWidget {
  const ReviewRoute({
    super.key,
    required this.source,
    required this.destinations,
    this.sourcePool,
    this.sourceAddressSourceLabel,
    this.sourceCaution = false,
    this.voting = false,
    this.internalMove = false,
    this.compact = false,
  });
  final String source;
  final String? sourcePool;
  final String? sourceAddressSourceLabel;
  final bool sourceCaution;
  final List<ReviewRouteNode> destinations;
  final bool voting;
  final bool internalMove;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final progress = ReviewMotion.of(context);
    Widget path(double value) => SizedBox(
      height: 32,
      child: CustomPaint(
        key: const ValueKey('review-route-path'),
        painter: _RoutePath(
          color: Theme.of(context).colorScheme.onSurface,
          value: VaultMotion.reduced(context) ? 0 : value,
          dashed: voting,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final theme = Theme.of(context).textTheme;
        double textWidth(String text, TextStyle? style) {
          var effective = DefaultTextStyle.of(context).style.merge(style);
          if (MediaQuery.boldTextOf(context)) {
            effective = effective.copyWith(fontWeight: FontWeight.bold);
          }
          final painter = TextPainter(
            text: TextSpan(text: text, style: effective),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        final fromNode = ReviewRouteNode(
          label: source,
          pool: sourcePool,
          addressSourceLabel: sourceAddressSourceLabel,
        );
        final labelWidth = (bounds.maxWidth - VaultSpacing.md) / 2;
        final stacked = [fromNode, ...destinations].any(
          (node) =>
              textWidth(node.label, theme.labelLarge) > labelWidth ||
              (node.pool != null &&
                  textWidth(node.pool!, theme.labelSmall) + 16 > labelWidth),
        );
        final verticalLabels =
            stacked ||
            [fromNode, ...destinations].any(
              (node) =>
                  node.pool != null &&
                  textWidth(node.label, theme.labelLarge) +
                          VaultSpacing.xs +
                          textWidth(node.pool!, theme.labelSmall) +
                          16 >
                      labelWidth,
            );
        Widget marker(
          ReviewRouteNode node,
          VaultGlyph icon,
          String key, {
          bool caution = false,
        }) {
          final public =
              caution || node.pool?.contains(ScreenCopy.transparent) == true;
          final color = public
              ? context.warningMark
              : Theme.of(context).colorScheme.onSurface;
          return Container(
            key: ValueKey(key),
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: context.groupedSurface,
            ),
            child: VaultIcon(icon, size: 18, color: color),
          );
        }

        Widget labels(ReviewRouteNode node, {bool trailing = false}) {
          final color =
              (node.pool?.contains(ScreenCopy.transparent) == true ||
                  (!trailing && sourceCaution))
              ? context.warningMark
              : Theme.of(context).colorScheme.onSurface;
          final children = <Widget>[
            Text(
              node.label,
              softWrap: !node.label.contains('Account '),
              textAlign: trailing ? TextAlign.end : TextAlign.start,
              style: theme.labelLarge,
            ),
            if (node.pool case final tag?)
              Container(
                margin: EdgeInsets.only(
                  top: verticalLabels ? VaultSpacing.xxs : 0,
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: compact ? 2 : 3,
                ),
                decoration: BoxDecoration(
                  color: context.groupedSurface,
                  borderRadius: BorderRadius.circular(VaultRadii.surface),
                ),
                child: Semantics(
                  container: node.poolSemanticsLabel != null,
                  label: node.poolSemanticsLabel,
                  excludeSemantics: node.poolSemanticsLabel != null,
                  child: Text(
                    tag,
                    textAlign: trailing ? TextAlign.end : TextAlign.start,
                    style: theme.labelSmall?.copyWith(color: color),
                  ),
                ),
              ),
            if (node.addressSourceLabel case final source?)
              Text(
                source,
                textAlign: trailing ? TextAlign.end : TextAlign.start,
                style: theme.labelSmall?.copyWith(color: color),
              ),
          ];
          if (!verticalLabels) {
            return Wrap(
              alignment: trailing ? WrapAlignment.end : WrapAlignment.start,
              crossAxisAlignment: WrapCrossAlignment.start,
              spacing: VaultSpacing.xs,
              runSpacing: VaultSpacing.xxs,
              children: children,
            );
          }
          return Column(
            crossAxisAlignment: trailing
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: children,
          );
        }

        final destinationLabels = Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final (index, node) in destinations.indexed) ...[
              if (index > 0) ...[
                const SizedBox(height: VaultSpacing.sm),
                marker(
                  node,
                  voting
                      ? VaultGlyph.vote
                      : internalMove
                      ? VaultGlyph.wallet
                      : VaultGlyph.arrowOutward,
                  'review-route-destination-icon-$index',
                ),
                const SizedBox(height: VaultSpacing.xs),
              ],
              labels(node, trailing: true),
            ],
          ],
        );
        final connector = progress == null
            ? path(0)
            : ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (context, value, _) => path(value),
              );
        return Column(
          key: ValueKey(
            stacked ? 'review-route-stacked' : 'review-route-horizontal',
          ),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                marker(
                  fromNode,
                  VaultGlyph.wallet,
                  'review-route-source-icon',
                  caution: sourceCaution,
                ),
                const SizedBox(width: VaultSpacing.xs),
                Expanded(child: connector),
                const SizedBox(width: VaultSpacing.xs),
                if (destinations.isNotEmpty)
                  marker(
                    destinations.first,
                    voting
                        ? VaultGlyph.vote
                        : internalMove
                        ? VaultGlyph.wallet
                        : VaultGlyph.arrowOutward,
                    'review-route-destination-icon-0',
                  ),
              ],
            ),
            const SizedBox(height: VaultSpacing.xxs),
            if (stacked) ...[
              labels(fromNode),
              const SizedBox(height: VaultSpacing.xs),
              destinationLabels,
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: labels(fromNode)),
                  const SizedBox(width: VaultSpacing.md),
                  Expanded(child: destinationLabels),
                ],
              ),
          ],
        );
      },
    );
  }
}

class _RoutePath extends CustomPainter {
  const _RoutePath({
    required this.color,
    required this.value,
    required this.dashed,
  });
  final Color color;
  final double value;
  final bool dashed;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    final end = size.width - 5, y = size.height / 2;
    if (dashed) {
      for (double x = 3; x < end; x += 7) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 3, end), y), pen);
      }
    } else {
      canvas.drawLine(Offset(3, y), Offset(end, y), pen);
    }
    canvas.drawLine(Offset(end - 5, y - 4), Offset(end, y), pen);
    canvas.drawLine(Offset(end - 5, y + 4), Offset(end, y), pen);
    if (value > 0) {
      canvas.drawCircle(Offset(3 + (end - 3) * value, y), 3.5, pen);
    }
  }

  @override
  bool shouldRepaint(_RoutePath old) =>
      color != old.color || value != old.value || dashed != old.dashed;
}

enum ReviewSegmentKind { recipient, fee, retained }

@immutable
class ReviewValueSegment {
  const ReviewValueSegment({
    required this.label,
    required this.amount,
    required this.kind,
    this.showLegend = true,
  });
  final String label;
  final int amount;
  final ReviewSegmentKind kind;
  final bool showLegend;
}

class ReviewValueBar extends StatelessWidget {
  const ReviewValueBar({
    super.key,
    required this.total,
    required this.segments,
  });
  final int total;
  final List<ReviewValueSegment> segments;
  @override
  Widget build(BuildContext context) {
    final reconciles =
        total > 0 && segments.fold<int>(0, (sum, s) => sum + s.amount) == total;
    Color color(ReviewSegmentKind kind) => switch (kind) {
      ReviewSegmentKind.recipient => Theme.of(context).colorScheme.onSurface,
      ReviewSegmentKind.fee => context.warningMark,
      ReviewSegmentKind.retained => context.secondaryText,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (reconciles) ...[
          ExcludeSemantics(
            child: TweenAnimationBuilder<double>(
              key: ValueKey('review-value-bar-$total'),
              tween: Tween(begin: VaultMotion.reduced(context) ? 1 : 0, end: 1),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              builder: (context, fill, _) => ClipRRect(
                borderRadius: BorderRadius.circular(VaultRadii.valueBar),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: fill,
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      height: 8,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final s in segments)
                            if (s.amount > 0)
                              Expanded(
                                flex: s.amount,
                                child: ColoredBox(color: color(s.kind)),
                              ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        for (final s in segments)
          if (s.showLegend)
            Semantics(
              label: ScreenCopy.amountSemantics(
                s.label,
                ReviewCurrency.amount(context, s.amount),
              ),
              excludeSemantics: true,
              child: VaultFactRow(
                label: s.label,
                labelChild: Row(
                  children: [
                    ExcludeSemantics(
                      child: SizedBox(
                        key: ValueKey('review-legend-swatch-${s.label}'),
                        width: 8,
                        height: 8,
                        child: ColoredBox(color: color(s.kind)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.label,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                    ),
                  ],
                ),
                labelStyle: Theme.of(context).textTheme.bodyLarge,
                valueChild: VaultAmountText(s.amount, style: VaultType.value),
              ),
            ),
      ],
    );
  }
}

class ReviewResultBox extends StatelessWidget {
  const ReviewResultBox({
    super.key,
    required this.title,
    this.message,
    this.caution = false,
    this.compact = false,
  });
  final String title;
  final String? message;
  final bool caution;
  final bool compact;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(compact ? 8 : 12),
    decoration: BoxDecoration(
      color: context.groupedSurface,
      borderRadius: BorderRadius.circular(VaultRadii.surface),
      border: BorderDirectional(
        start: BorderSide(
          color: caution ? context.warningMark : context.secondaryText,
          width: 2,
        ),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            VaultIcon(
              caution ? VaultGlyph.globe : VaultGlyph.shield,
              size: 18,
              color: caution ? context.warningMark : context.secondaryText,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleSmall),
            ),
          ],
        ),
        if (message case final message?) ...[
          const SizedBox(height: 4),
          Text(message, style: Theme.of(context).textTheme.bodyLarge),
        ],
      ],
    ),
  );
}

/// Ordered native members, without another navigation or approval step.
class ReviewStepChips extends StatelessWidget {
  const ReviewStepChips({super.key, required this.count, this.ordinal});
  final int count;
  final int? ordinal;
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final index
          in ordinal == null ? List.generate(count, (i) => i) : [ordinal!])
        Container(
          padding: VaultSheetScope.contains(context)
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: VaultSheetScope.contains(context)
                ? Colors.transparent
                : context.groupedSurface,
            borderRadius: BorderRadius.circular(VaultRadii.surface),
          ),
          child: Text(
            ScreenCopy.transactionOf(index + 1, count),
            style: VaultSheetScope.contains(context)
                ? VaultSheetTokens.groupTitle
                : Theme.of(context).textTheme.labelMedium,
          ),
        ),
    ],
  );
}
