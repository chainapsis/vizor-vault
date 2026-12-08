import 'package:material_ui/material_ui.dart';

import '../../../core/review/spend_review.dart';
import '../../../core/review/review_format.dart'
    show formatZat, formatBlockHeight;
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/pool_badge.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/design/widgets/vault_button.dart';
import 'review_presentation.dart';
import 'sapling_payment_chip.dart';
import 'owned_move_presentation.dart';

/// The product transaction facts still come from the immutable native review.
class PaymentDetailsScreen extends StatelessWidget {
  const PaymentDetailsScreen({
    super.key,
    required this.review,
    required this.account,
    required this.moreDetails,
    required this.onBack,
    this.moveZat,
    this.kindLabel,
  });

  final SpendReview review;
  final String account;
  final Widget moreDetails;
  final VoidCallback onBack;
  final int? moveZat;
  final String? kindLabel;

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
    final move = moveZat;
    final owned = reviewProvesOwnedDestinations([review]);
    final unit = review.network == SpendNetwork.testnet ? 'TAZ' : 'ZEC';
    String amount(int value) => move == null
        ? formatZat(value)
        : '${formatReviewZecAmount(value)} $unit';

    final publicRecipients = review.paymentDestinations
        .where((output) => output.pool == SpendPool.transparent)
        .length;
    final allPublic =
        publicRecipients > 0 &&
        publicRecipients == review.paymentDestinations.length;
    final publicOutputs = review.outputs
        .where(
          (output) =>
              output.pool == SpendPool.transparent && output.amountZat > 0,
        )
        .length;
    final kind = kindLabel != null
        ? KindRow(kindLabel!)
        : saplingChip != null
        ? KindRow(saplingChip.label)
        : move != null
        ? const KindRow('Migration')
        : hasOneTimeInput
        ? const KindRow(ScreenCopy.oneTimeAddress, caveat: 'Experimental')
        : publicRecipients > 0
        ? KindRow(
            allPublic ? ScreenCopy.transparent : 'Mixed',
            caveat: '$publicRecipients transparent',
          )
        : const KindRow(ScreenCopy.shieldedPayment);
    return StepScaffold(
      title: ScreenCopy.transactionDetails,
      onBack: onBack,
      content: [
        Section(children: [kind]),
        sectionGap,
        if (sources.isNotEmpty || destinations.isNotEmpty) ...[
          Section(
            label: 'Pools',
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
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
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: hasTransparent
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: Center(child: WarnMark(size: 17)),
                                )
                              : Icon(VaultIcons.okFill, size: 20, color: c.ok),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            !hasTransparent
                                ? 'Stays shielded'
                                : publicOutputs > 0
                                ? '$publicOutputs ${publicOutputs == 1 ? 'output is' : 'outputs are'} transparent'
                                : ScreenCopy.publicInputPrivacy,
                            style: t.callout.copyWith(
                              color: hasTransparent ? c.warnInk : c.ok,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          sectionGap,
        ],
        Section(
          label: ScreenCopy.inputs,
          children: [
            for (final pool in review.poolBalances)
              if (pool.inputZat != 0)
                DetailRow(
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
        Section(
          label: ScreenCopy.outputs,
          children: [
            if (owned && move != null) ...[
              DetailRow(
                label: 'To this vault',
                value: amount(move),
                below: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final output in review.outputs)
                      if (output.amountZat > 0) AddressBlock(output.address),
                  ],
                ),
              ),
              if (review.outputs.fold<int>(
                    0,
                    (sum, output) => sum + output.amountZat,
                  ) >
                  move)
                DetailRow(
                  label: 'Change · yours',
                  value: amount(
                    review.outputs.fold<int>(
                          0,
                          (sum, output) => sum + output.amountZat,
                        ) -
                        move,
                  ),
                ),
            ] else if (owned) ...[
              for (final output in review.outputs)
                if (output.amountZat > 0)
                  DetailRow(
                    label:
                        move == null &&
                            output.role == SpendOutputRole.ownedInternal
                        ? 'Change · yours'
                        : 'To this vault',
                    value: amount(output.amountZat),
                    below: AddressBlock(output.address),
                  ),
            ] else if (move != null) ...[
              DetailRow(label: 'To this vault', value: amount(move)),
              DetailRow(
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
                DetailRow(
                  label: 'To ${compactReviewAddress(output.address)}',
                  value: amount(output.amountZat),
                ),
              if (review.internalOutputs.isNotEmpty)
                DetailRow(
                  label: 'Change · yours',
                  value: amount(
                    review.internalOutputs.fold<int>(
                      0,
                      (total, output) => total + output.amountZat,
                    ),
                  ),
                ),
            ],
            DetailRow(label: 'Fee', value: amount(review.feeZat)),
          ],
        ),
        sectionGap,
        Section(
          label: ScreenCopy.expiry,
          footer: "Vizor Vault can't see the current block height.",
          children: [
            if (review.expiryHeight == 0)
              const DetailRow(
                label: ScreenCopy.expiry,
                value: ScreenCopy.noExpiry,
              )
            else
              DetailRow(
                label: 'Expires at block',
                value: formatBlockHeight(review.expiryHeight),
              ),
          ],
        ),
        sectionGap,
        Section(
          children: [
            DetailRow(
              label: ScreenCopy.accountLabel,
              value:
                  '$account · ${review.network == SpendNetwork.testnet ? 'Testnet' : 'Mainnet'}',
            ),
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
        padding: const EdgeInsets.fromLTRB(7, 4, 9, 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PoolIcon(shielded: pool != SpendPool.transparent),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                _poolName(pool),
                style: context.type.callout.copyWith(
                  color: c.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
