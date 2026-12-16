part of 'review_route.dart';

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
