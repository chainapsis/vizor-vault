import 'package:material_ui/material_ui.dart';

import '../../../core/review/spend_review.dart';
import '../../../core/review/review_format.dart' show formatZat;
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/review_parts.dart'
    show ChipTone, KindChip, sectionGap;
import 'current_review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import 'review_presentation.dart';
import 'sapling_payment_chip.dart';

/// The product transaction facts still come from the immutable native review.
class CurrentPaymentDetailsScreen extends StatelessWidget {
  const CurrentPaymentDetailsScreen({
    super.key,
    required this.review,
    required this.account,
    required this.moreDetails,
    required this.onBack,
    this.saplingMoveZat,
  });

  final SpendReview review;
  final String account;
  final Widget moreDetails;
  final VoidCallback onBack;
  final int? saplingMoveZat;

  @override
  Widget build(BuildContext context) {
    final sources = {
      for (final pool in review.poolBalances)
        if (pool.inputZat != 0) pool.pool,
    };
    final saplingChip = saplingPaymentChip([review]);
    final destinations = saplingChip != null
        ? review.paymentDestinations.map((output) => output.pool).toSet()
        : {
            for (final pool in review.poolBalances)
              if (pool.outputZat != 0) pool.pool,
          };
    final hasTransparent =
        review.transparentInputs.isNotEmpty ||
        review.outputs.any((output) => output.pool == SpendPool.transparent);
    final shieldedNotes = <SpendPool, int>{};
    for (final input in review.inputs) {
      if (input.authorization == SpendInputAuthorization.required) {
        shieldedNotes.update(
          input.pool,
          (count) => count + 1,
          ifAbsent: () => 1,
        );
      }
    }
    final hasOneTimeInput = review.inputs.any(
      (input) =>
          input.authorization == SpendInputAuthorization.required &&
          input.addressSource == SpendInputAddressSource.oneTime,
    );
    final c = context.colors;
    final t = context.type;
    final move = saplingMoveZat;
    final unit = review.network == SpendNetwork.testnet ? 'TAZ' : 'ZEC';
    String amount(int value) => move == null
        ? formatZat(value)
        : '${formatReviewZecAmount(value)} $unit';

    final chip =
        saplingChip ??
        (move != null
            ? const KindChip(label: 'Migration', icon: VaultIcons.layers)
            : hasOneTimeInput
            ? const KindChip(
                label: ScreenCopy.oneTimeExperimentalChip,
                icon: VaultIcons.experimental,
                tone: ChipTone.warn,
              )
            : hasTransparent
            ? const KindChip(
                label: ScreenCopy.transparent,
                icon: VaultIcons.warnFill,
                tone: ChipTone.warn,
              )
            : const KindChip(
                label: ScreenCopy.shieldedPayment,
                icon: VaultIcons.shield,
              ));
    return StepScaffold(
      title: ScreenCopy.transactionDetails,
      onBack: onBack,
      content: [
        Center(child: chip),
        const SizedBox(height: 28),
        if (sources.isNotEmpty || destinations.isNotEmpty) ...[
          CurrentSection(
            label: 'Pools',
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final pool in sources) _PoolTag(pool),
                        if (sources.isNotEmpty && destinations.isNotEmpty)
                          Semantics(
                            label: ScreenCopy.to,
                            child: Icon(
                              VaultIcons.arrowForward,
                              size: 20,
                              color: c.inkTertiary,
                            ),
                          ),
                        for (final pool in destinations) _PoolTag(pool),
                      ],
                    ),
                    if (!hasTransparent) ...[
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(VaultIcons.okFill, size: 20, color: c.ok),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Stays shielded',
                              style: t.callout.copyWith(
                                color: c.ok,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          sectionGap,
        ],
        CurrentSection(
          label: ScreenCopy.inputs,
          children: [
            for (final pool in review.poolBalances)
              if (pool.inputZat != 0)
                CurrentDetailRow(
                  label: pool.pool == SpendPool.transparent
                      ? 'Inputs · ${_poolName(pool.pool)}'
                      : _shieldedNoteLabel(
                          shieldedNotes[pool.pool] ?? 0,
                          pool.pool,
                        ),
                  value: amount(pool.inputZat),
                ),
          ],
        ),
        sectionGap,
        CurrentSection(
          label: ScreenCopy.outputs,
          children: [
            if (move != null) ...[
              CurrentDetailRow(label: 'To this vault', value: amount(move)),
              CurrentDetailRow(
                label: 'Change · yours',
                value: amount(
                  review.outputs.fold(
                        0,
                        (sum, output) => sum + output.amountZat,
                      ) -
                      move,
                ),
              ),
            ] else ...[
              for (final output in review.paymentDestinations)
                CurrentDetailRow(
                  label: 'To ${compactReviewAddress(output.address)}',
                  value: amount(output.amountZat),
                ),
              if (review.internalOutputs.isNotEmpty)
                CurrentDetailRow(
                  label: 'Change · yours',
                  value: amount(
                    review.internalOutputs.fold<int>(
                      0,
                      (total, output) => total + output.amountZat,
                    ),
                  ),
                ),
            ],
            CurrentDetailRow(label: 'Fee', value: amount(review.feeZat)),
          ],
        ),
        sectionGap,
        CurrentSection(
          label: ScreenCopy.expiry,
          footer: "Vault can't see the current block height.",
          children: [
            if (review.expiryHeight == 0)
              const CurrentDetailRow(
                label: ScreenCopy.expiry,
                value: ScreenCopy.noExpiry,
              )
            else
              CurrentDetailRow(
                label: 'Expires at block',
                value: '${review.expiryHeight}',
              ),
          ],
        ),
        sectionGap,
        CurrentSection(
          children: [
            CurrentDetailRow(label: ScreenCopy.accountLabel, value: account),
          ],
        ),
        sectionGap,
        moreDetails,
      ],
      actions: [
        VaultButton.secondary(label: 'Back to review', onPressed: onBack),
      ],
    );
  }
}

String _shieldedNoteLabel(int count, SpendPool pool) =>
    '$count ${count == 1 ? 'note' : 'notes'} · ${_poolName(pool)}';

String _poolName(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => 'Sapling',
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};

class _PoolTag extends StatelessWidget {
  const _PoolTag(this.pool);
  final SpendPool pool;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: pool == SpendPool.transparent ? c.warnSoft : c.surfaceSunken,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(10)),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        child: Text(_poolName(pool), style: context.type.callout),
      ),
    );
  }
}
