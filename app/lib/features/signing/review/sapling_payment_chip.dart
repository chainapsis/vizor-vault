import 'package:material_ui/material_ui.dart';

import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Summarizes the verified funded pools and payment destinations.
KindChip? saplingPaymentChip(Iterable<SpendReview> reviews) {
  if (!reviews.any(
    (review) => review.hasSaplingSpends && !review.isShieldedSaplingMove,
  )) {
    return null;
  }
  final sources = {
    for (final review in reviews)
      for (final balance in review.poolBalances)
        if (balance.inputZat > 0) balance.pool,
  };
  final destinations = {
    for (final review in reviews)
      for (final output in review.paymentDestinations) output.pool,
  };
  if (sources.isEmpty || destinations.isEmpty) return null;

  String label(SpendPool pool) => switch (pool) {
    SpendPool.sapling => ScreenCopy.sapling,
    SpendPool.orchard => ScreenCopy.orchard,
    SpendPool.ironwood => ScreenCopy.ironwood,
    SpendPool.transparent => ScreenCopy.transparent,
  };
  final from = sources.map(label).join(' + ');
  final to = destinations.map(label).join(' + ');
  final isPublic = destinations.contains(SpendPool.transparent);
  return KindChip(
    label: l10n.flowFromTo(from, to),
    icon: isPublic ? VaultIcons.warnFill : VaultIcons.shield,
    tone: isPublic ? ChipTone.warn : ChipTone.neutral,
    labelContent: Builder(
      builder: (context) => Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          Text(from),
          Icon(
            VaultIcons.arrowForward,
            size: 16,
            color: context.colors.inkTertiary,
          ),
          Text(to),
        ],
      ),
    ),
  );
}
