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

part 'review_inline_warnings.dart';
part 'review_action_amount.dart';
part 'review_value_bar.dart';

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
