import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/review.dart' show formatZat;
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';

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

class ReviewActionAmount extends StatelessWidget {
  const ReviewActionAmount({
    super.key,
    required this.action,
    required this.amountZat,
  });
  final String action;
  final int amountZat;
  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('review-action-amount'),
    label: '$action ${formatZat(amountZat)}',
    excludeSemantics: true,
    child: LayoutBuilder(
      builder: (context, bounds) {
        TextStyle effectiveStyle(TextStyle style) {
          final inherited = DefaultTextStyle.of(context).style.merge(style);
          return MediaQuery.boldTextOf(context)
              ? inherited.copyWith(fontWeight: FontWeight.bold)
              : inherited;
        }

        final style = effectiveStyle(
          HazeType.amount.copyWith(
            fontSize: MediaQuery.textScalerOf(context).scale(16) >= 24
                ? 28
                : 44,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        );
        final actionStyle = effectiveStyle(
          Theme.of(context).textTheme.labelLarge!,
        );
        final scaler = MediaQuery.textScalerOf(context);
        final parts = splitZat(amountZat);
        final full = '${parts.significant}${parts.trailing}';
        final labelPainter = TextPainter(
          text: TextSpan(text: action, style: actionStyle),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout();
        final amountPainter = TextPainter(
          text: TextSpan(
            style: style,
            children: hazeAmountSpans(
              context,
              amountZat,
              unitStyle: HazeType.value,
            ),
          ),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout();
        final inline =
            labelPainter.width + 8 + amountPainter.width <= bounds.maxWidth;
        labelPainter.dispose();
        amountPainter.dispose();
        Widget amount(double width) {
          final paint = TextPainter(
            text: TextSpan(
              style: style,
              children: hazeAmountSpans(
                context,
                amountZat,
                unitStyle: HazeType.value,
              ),
            ),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
          )..layout();
          final fits = paint.width <= width;
          paint.dispose();
          if (fits) {
            return HazeAmountText(
              amountZat,
              style: style,
              unitStyle: HazeType.value,
            );
          }
          final dot = full.indexOf('.');
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(full.substring(0, dot + 1), style: style),
              Text.rich(
                TextSpan(
                  style: style,
                  children: [
                    if (parts.significant.length > dot + 1)
                      TextSpan(
                        text: full.substring(dot + 1, parts.significant.length),
                      ),
                    TextSpan(
                      text: full.substring(
                        math.max(dot + 1, parts.significant.length),
                      ),
                      style: TextStyle(color: context.secondaryText),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(left: 8, bottom: 5),
                child: Text('ZEC', style: HazeType.value),
              ),
            ],
          );
        }

        if (inline) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(action, style: actionStyle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, bounds) => amount(bounds.maxWidth),
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(action, style: actionStyle),
            const SizedBox(height: 4),
            amount(bounds.maxWidth),
          ],
        );
      },
    ),
  );
}

@immutable
class ReviewRouteNode {
  const ReviewRouteNode({required this.label, this.pool});
  final String label;
  final String? pool;
}

/// Pool tags come from the verified projection, never an address prefix.
class ReviewRoute extends StatelessWidget {
  const ReviewRoute({
    super.key,
    required this.source,
    required this.destinations,
    this.sourcePool,
    this.sourceCaution = false,
    this.voting = false,
    this.compact = false,
  });
  final String source;
  final String? sourcePool;
  final bool sourceCaution;
  final List<ReviewRouteNode> destinations;
  final bool voting;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final progress = ReviewMotion.of(context);
    Widget path(double value, {bool stacked = false}) => SizedBox(
      width: stacked ? 24 : 44,
      height: 32,
      child: CustomPaint(
        key: const ValueKey('review-route-path'),
        painter: _RoutePath(
          color: Theme.of(context).colorScheme.onSurface,
          value: HazeMotion.reduced(context) ? 0 : value,
          dashed: voting,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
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

        // Keep account words and pool badges intact at the user's text size.
        // Stack the same nodes when either column cannot hold their content.
        final labelWidth = (bounds.maxWidth - 44) / 2 - (compact ? 44 : 0);
        final theme = Theme.of(context).textTheme;
        final stacked =
            [
              ReviewRouteNode(label: source, pool: sourcePool),
              ...destinations,
            ].any(
              (node) =>
                  node.label
                      .split(RegExp(r'\s+'))
                      .any(
                        (word) =>
                            textWidth(word, theme.labelLarge) > labelWidth,
                      ) ||
                  (node.pool != null &&
                      textWidth(node.pool!, theme.labelSmall) + 16 >
                          labelWidth),
            );
        final from = _Node(
          compact: compact,
          label: source,
          pool: sourcePool,
          caution: sourceCaution,
          icon: Icons.account_balance_wallet_outlined,
        );
        final to = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final node in destinations)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _Node(
                  compact: compact,
                  label: node.label,
                  pool: node.pool,
                  icon: voting
                      ? Icons.how_to_vote_outlined
                      : Icons.arrow_outward_rounded,
                ),
              ),
          ],
        );
        final connector = progress == null
            ? path(0, stacked: stacked)
            : ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (context, value, _) => path(value, stacked: stacked),
              );
        if (stacked) {
          return Column(
            key: const ValueKey('review-route-stacked'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              from,
              Align(
                alignment: Alignment.centerLeft,
                child: RotatedBox(quarterTurns: 1, child: connector),
              ),
              to,
            ],
          );
        }
        return Row(
          key: const ValueKey('review-route-horizontal'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: from),
            Padding(padding: const EdgeInsets.only(top: 5), child: connector),
            Expanded(child: to),
          ],
        );
      },
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({
    required this.label,
    required this.pool,
    required this.icon,
    this.caution = false,
    this.compact = false,
  });
  final String label;
  final String? pool;
  final IconData icon;
  final bool caution;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final caution = this.caution || pool?.contains('Transparent') == true;
    final color = caution
        ? context.warningMark
        : Theme.of(context).colorScheme.onSurface;
    final marker = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: context.groupedSurface,
        border: Border.all(
          color: caution ? color : Theme.of(context).dividerColor,
        ),
      ),
      child: Icon(icon, size: 18, color: color),
    );
    final labels = <Widget>[
      Text(label, style: Theme.of(context).textTheme.labelLarge),
      if (pool case final tag?)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: context.groupedSurface,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              tag,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: color),
            ),
          ),
        ),
    ];
    if (!compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [marker, const SizedBox(height: 6), ...labels],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        marker,
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: labels,
          ),
        ),
      ],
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
              tween: Tween(begin: HazeMotion.reduced(context) ? 1 : 0, end: 1),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              builder: (context, fill, _) => ClipRRect(
                borderRadius: BorderRadius.circular(5),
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
              label: '${s.label}, ${formatZat(s.amount)}',
              excludeSemantics: true,
              child: HazeFactRow(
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
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
                labelStyle: Theme.of(context).textTheme.bodySmall,
                valueChild: HazeAmountText(s.amount, style: HazeType.value),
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
    required this.message,
    this.caution = false,
    this.compact = false,
  });
  final String title, message;
  final bool caution;
  final bool compact;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(compact ? 8 : 12),
    decoration: BoxDecoration(
      color: context.groupedSurface,
      borderRadius: BorderRadius.circular(12),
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
            Icon(
              caution ? Icons.public : Icons.shield_outlined,
              size: 18,
              color: caution ? context.warningMark : context.secondaryText,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleSmall),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(message, style: Theme.of(context).textTheme.bodySmall),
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: context.groupedSurface,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '${index + 1} of $count',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
    ],
  );
}
