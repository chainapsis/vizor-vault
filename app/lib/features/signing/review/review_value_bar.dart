part of 'review_route.dart';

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
