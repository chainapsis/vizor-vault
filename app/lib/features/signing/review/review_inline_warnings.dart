import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/vault_icon.dart';

/// Presents the native fee warning without interpreting fee policy in Dart.
class NetworkFeeWarning extends StatelessWidget {
  const NetworkFeeWarning({super.key})
    : text = ScreenCopy.feeAboveStandardWarning;
  const NetworkFeeWarning._below() : text = ScreenCopy.feeBelowStandardWarning;

  final String text;

  static NetworkFeeWarning? forRound(NativeSigningRoundReview round) {
    if (round.shielded?.feeWarning == ShieldedFeeWarning.belowStandard) {
      return const NetworkFeeWarning._below();
    }
    return round.feeAboveStandard ? const NetworkFeeWarning() : null;
  }

  @override
  Widget build(BuildContext context) => _InlineReviewWarning(
    text: text,
    style: Theme.of(context).textTheme.bodyLarge
        ?.copyWith(color: context.colors.inkSecondary),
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
        ?.copyWith(color: context.colors.inkSecondary),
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
                  color: context.colors.warnInk,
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
