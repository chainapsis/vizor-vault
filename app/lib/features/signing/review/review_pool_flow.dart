import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_sheet.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

String reviewPoolName(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};

/// A recipient's entry in the label table. A TEX address keeps its own name,
/// and a shielded recipient carries no qualifier on either network.
String reviewRecipientKind({
  required SpendAddressKind? addressKind,
  required bool transparent,
}) => switch (addressKind) {
  SpendAddressKind.quantumSafe => ScreenCopy.postQuantumAddressKind,
  SpendAddressKind.tex => ScreenCopy.texAddress,
  _ when transparent => ScreenCopy.transparent,
  _ => ScreenCopy.shieldedAddressKind,
};

String reviewSourceName(SpendPool pool, CoinFunding? funding) =>
    pool == SpendPool.transparent
    ? switch (funding) {
        CoinFunding.quantumSafe => ScreenCopy.postQuantumAddressKind,
        CoinFunding.mixed => ScreenCopy.mixed,
        CoinFunding.transparent || null => ScreenCopy.transparent,
      }
    : reviewPoolName(pool);

CoinFunding? reviewTransparentOutputFunding(Iterable<SpendOutput> outputs) {
  var postQuantum = false;
  var transparent = false;
  for (final output in outputs) {
    if (output.pool != SpendPool.transparent) continue;
    if (output.receiverKind == SpendReceiverKind.quantumSafe ||
        output.addressKind == SpendAddressKind.quantumSafe) {
      postQuantum = true;
    } else {
      transparent = true;
    }
  }
  return switch ((postQuantum, transparent)) {
    (true, true) => CoinFunding.mixed,
    (true, false) => CoinFunding.quantumSafe,
    (false, true) => CoinFunding.transparent,
    (false, false) => null,
  };
}

/// The two sides use the same native per-member pool values on both pages.
/// Repeated pools retain each member's value; this widget computes no totals.
class ReviewPoolFlow extends StatefulWidget {
  const ReviewPoolFlow({
    super.key,
    required this.reviews,
    this.round,
    this.memberCoinFunding,
  });

  /// HWKS projects a single shielded flow without per-pool PCZT balances.
  /// Funds always arrive on the new keys, which carry no qualifier; only a
  /// key upgrade marks the old keys it moves them from.
  static Widget shielded(ShieldedRoundReview review) {
    const destination = ScreenCopy.shieldedAddressKind;
    final source = review.keySwitch
        ? ScreenCopy.shieldedOldKeysKind
        : destination;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(source),
        const Icon(
          VaultIcons.arrowForward,
          size: 20,
          semanticLabel: ScreenCopy.to,
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Flexible(child: Text(destination)),
            const SizedBox(width: 6),
            const PoolIcon(shielded: true),
          ],
        ),
      ],
    );
  }

  final NativeSigningRoundReview? round;
  final CoinFunding? memberCoinFunding;
  final List<SpendReview> reviews;

  static Set<SpendPool> _pools(
    Iterable<SpendReview> reviews, {
    required bool input,
  }) => {
    for (final review in reviews)
      for (final pool in review.poolBalances)
        if ((input ? pool.inputZat : pool.outputZat) > 0) pool.pool,
  };

  /// The vertical padding of a [DetailRow] that holds this flow. A side with
  /// several pools is a 48pt target, which takes 2pt from the row's own padding
  /// on each edge instead of making the row taller.
  static double? rowPadding(Iterable<SpendReview> reviews) =>
      [true, false].any((input) => _pools(reviews, input: input).length > 1)
      ? 11
      : null;

  @override
  State<ReviewPoolFlow> createState() => _ReviewPoolFlowState();
}

class _ReviewPoolFlowState extends State<ReviewPoolFlow> {
  ModalRoute<void>? _sheetRoute;
  NavigatorState? _sheetNavigator;

  @override
  void dispose() {
    final route = _sheetRoute;
    final navigator = _sheetNavigator;
    // Retiring the bound review must also retire this read-only child sheet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route?.isActive == true && navigator?.mounted == true) {
        navigator!.removeRoute(route!);
      }
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reviews = widget.reviews;
    final from = ReviewPoolFlow._pools(reviews, input: true);
    final to = ReviewPoolFlow._pools(reviews, input: false);
    String poolLabel(int index, SpendPool pool, bool input) {
      final name = input
          ? reviewSourceName(
              pool,
              widget.round?.members[index].coinFunding ??
                  widget.memberCoinFunding,
            )
          : reviewSourceName(
              pool,
              reviewTransparentOutputFunding(reviews[index].outputs),
            );
      return reviews.length > 1
          ? '${ScreenCopy.transactionOf(index + 1, reviews.length)} · $name'
          : name;
    }

    void open() async {
      if (_sheetRoute != null) return;
      await showVaultSheet<void>(
        context,
        builder: (sheetContext, close) {
          _sheetRoute = ModalRoute.of<void>(sheetContext);
          _sheetNavigator = Navigator.of(sheetContext);
          return VaultSheetContents(
            title: 'Pools',
            onClose: close,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final input in [true, false]) ...[
                  Section(
                    label: input ? 'From' : ScreenCopy.to,
                    children: [
                      for (final (index, review) in reviews.indexed)
                        for (final pool in review.poolBalances)
                          if ((input ? pool.inputZat : pool.outputZat) > 0)
                            DetailRow(
                              label: poolLabel(index, pool.pool, input),
                              value: review.network.amount(
                                input ? pool.inputZat : pool.outputZat,
                              ),
                            ),
                    ],
                  ),
                  if (input) sectionGap,
                ],
              ],
            ),
          );
        },
      );
      await _sheetRoute?.completed;
      _sheetRoute = null;
      _sheetNavigator = null;
    }

    Widget side(
      Set<SpendPool> pools,
      String direction, {
      CoinFunding? funding,
    }) {
      final multiple = pools.length > 1;
      final transparent = pools.contains(SpendPool.transparent);
      final label = multiple
          ? transparent
                ? ScreenCopy.mixed
                : 'Shielded'
          : pools.isEmpty
          ? '—'
          : reviewSourceName(pools.single, funding);
      final tag = DecoratedBox(
        decoration: ShapeDecoration(
          color: transparent
              ? context.colors.warnSoft
              : context.colors.surfaceSunken,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: PoolBadge(shielded: !transparent, label: label),
              ),
              if (multiple) ...[
                const SizedBox(width: 4),
                VaultIcon(
                  VaultGlyph.chevronDown,
                  size: 16,
                  color: context.colors.inkSecondary,
                ),
              ],
            ],
          ),
        ),
      );
      if (!multiple) return tag;
      return Semantics(
        label: '$direction pools, $label. Show pool amounts',
        button: true,
        enabled: true,
        onTap: open,
        excludeSemantics: true,
        child: VaultRowPress(
          onTap: open,
          excludeFromSemantics: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Center(widthFactor: 1, heightFactor: 1, child: tag),
          ),
        ),
      );
    }

    final funding =
        widget.round?.presentation.coinFunding ?? widget.memberCoinFunding;
    final outputFunding = reviewTransparentOutputFunding(
      reviews.expand((review) => review.outputs),
    );
    return Wrap(
      spacing: 4,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        side(from, 'From', funding: funding),
        const Icon(
          key: ValueKey('review-pool-direction'),
          VaultIcons.arrowForward,
          size: 20,
          semanticLabel: ScreenCopy.to,
        ),
        side(to, ScreenCopy.to, funding: outputFunding),
      ],
    );
  }
}
