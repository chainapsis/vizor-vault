import 'package:material_ui/material_ui.dart';

import '../../../core/review/spend_review.dart';
import '../../../core/review/review_format.dart'
    show formatZat, formatBlockHeight;
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/design/widgets/vault_button.dart';
import 'review_presentation.dart';
import 'sapling_payment_chip.dart';
import 'owned_move_presentation.dart';
import 'review_pool_flow.dart';
import 'review_decision_facts.dart';
import 'review_route.dart';
import 'review_details_components.dart' show ReviewSigningAccountValue;

/// The product transaction facts still come from the immutable native review.
class PaymentDetailsScreen extends StatelessWidget {
  const PaymentDetailsScreen({
    super.key,
    required this.review,
    required this.account,
    required this.onBack,
    this.moveZat,
    this.kindLabel,
    this.isPassphraseWallet = false,
    this.changeIndexUnusualOverride,
  });

  final SpendReview review;
  final String account;
  final bool isPassphraseWallet;
  final bool? changeIndexUnusualOverride;
  final VoidCallback onBack;
  final int? moveZat;
  final String? kindLabel;

  @override
  Widget build(BuildContext context) {
    final saplingChip = saplingPaymentChip([review]);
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
        Section(
          children: [
            kind,
            DetailRow(
              label: ScreenCopy.signingWith,
              valueContent: ReviewSigningAccountValue(
                accountLabel: account,
                isPassphraseWallet: isPassphraseWallet,
              ),
            ),
            DetailRow(
              label: ScreenCopy.networkLabel,
              value: review.network == SpendNetwork.testnet
                  ? ScreenCopy.zcashTestnet
                  : ScreenCopy.zcashMainnet,
            ),
          ],
        ),
        sectionGap,
        if (review.poolBalances.isNotEmpty) ...[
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
                    ReviewPoolFlow(reviews: [review]),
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
            ...reviewNonstandardInputRows(review),
          ],
        ),
        sectionGap,
        Section(
          label: ScreenCopy.outputs,
          children: [
            if (kindLabel == 'Shielding' && move != null)
              DetailRow(label: 'Shielded value increase', value: amount(move)),
            ...reviewOutputRows(review, move: owned && move != null),
            Column(
              children: [
                DetailRow(label: 'Fee', value: amount(review.feeZat)),
                if (review.feeAboveStandard)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: NetworkFeeWarning(),
                  ),
              ],
            ),
          ],
        ),
        sectionGap,
        if (changeIndexUnusualOverride ?? review.changeIndexUnusual)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: ChangeIndexUnusualWarning(),
          ),
        Section(
          label: ScreenCopy.expiry,
          footer: review.scope is DependentSpendScope
              ? '${ScreenCopy.offlineChainLimit} ${ScreenCopy.scheduleDetail}'
              : "Vizor Vault can't see the current block height.",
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
            ...reviewScheduleRows(review),
          ],
        ),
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
