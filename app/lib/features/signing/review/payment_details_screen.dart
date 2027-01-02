import 'review_exposure.dart';
import '../../../core/design/widgets/review_currency.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/review/review_format.dart' show formatBlockHeight;
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/review_parts.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/warn_mark.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import 'owned_move_presentation.dart';
import 'review_pool_flow.dart';
import 'review_decision_facts.dart';
import 'review_details_components.dart'
    show ReviewMemoText, ReviewSigningAccountValue;

/// The product transaction facts still come from the immutable native review.
class PaymentDetailsScreen extends StatelessWidget {
  const PaymentDetailsScreen({
    super.key,
    required SpendReview this.review,
    required this.account,
    required this.onBack,
    this.moveZat,
    this.coinFunding,
    this.round,
    this.kindLabel,
    this.isPassphraseWallet = false,
  }) : _shielded = null;

  const PaymentDetailsScreen.shielded({
    super.key,
    required ShieldedRoundReview review,
    required this.account,
    required this.onBack,
    this.isPassphraseWallet = false,
  }) : _shielded = review,
       review = null,
       round = null,
       moveZat = null,
       coinFunding = null,
       kindLabel = null;

  final SpendReview? review;
  final ShieldedRoundReview? _shielded;
  final String account;
  final bool isPassphraseWallet;
  final VoidCallback onBack;
  final int? moveZat;
  final CoinFunding? coinFunding;
  final NativeSigningRoundReview? round;
  final String? kindLabel;

  @override
  Widget build(BuildContext context) {
    final network = _shielded?.network ?? review!.network;
    final page = StepScaffold(
      title: ScreenCopy.transactionDetails,
      onBack: onBack,
      content: [
        Section(
          children: [
            DetailRow(
              label: ScreenCopy.signingWith,
              crossAxisAlignment: WrapCrossAlignment.center,
              textStyle: context.type.callout,
              valueContent: ReviewSigningAccountValue(
                accountLabel: account,
                isPassphraseWallet: isPassphraseWallet,
              ),
            ),
            DetailRow(
              label: ScreenCopy.networkLabel,
              textStyle: context.type.callout,
              value: network == SpendNetwork.testnet
                  ? ScreenCopy.zcashTestnet
                  : ScreenCopy.zcashMainnet,
            ),
          ],
        ),
        sectionGap,
        if (_shielded case final review?)
          ..._shieldedDetails(context, review)
        else
          ..._spendDetails(context, review!),
      ],
      actions: [
        VaultButton.secondary(label: 'Back to review', onPressed: onBack),
      ],
    );
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Allow for the title bar, Back dock and one visible fact.
      minimum: VaultTaskMinimum.withContent(context, 54),
      child: page,
    );
  }

  Widget _pools(
    BuildContext context,
    Widget flow, {
    String? exposure,
    bool selfUpgrade = false,
  }) {
    final c = context.colors;
    final t = context.type;
    return Section(
      label: 'Pools',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              flow,
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: exposure != null
                        ? const SizedBox.square(
                            dimension: 20,
                            child: Center(child: WarnMark(size: 17)),
                          )
                        : Icon(VaultIcons.okFill, size: 20, color: c.ok),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      exposure ??
                          (selfUpgrade
                              ? 'Stays shielded · No external recipient'
                              : 'Stays shielded'),
                      style: t.callout.copyWith(
                        color: exposure != null ? c.warnInk : c.ok,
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
    );
  }

  List<Widget> _spendDetails(BuildContext context, SpendReview review) {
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
    final move = moveZat;
    final ownedMove = move != null && decodedDestinationsAreOwned([review]);
    final amount = review.network.amount;
    final exposure = reviewExposure([review], round: round);
    return [
      if (review.poolBalances.isNotEmpty) ...[
        _pools(
          context,
          ReviewPoolFlow(reviews: [review], memberCoinFunding: coinFunding),
          exposure: exposure,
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
                    ? 'Inputs · ${reviewSourceName(pool.pool, coinFunding)}'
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
          ...reviewOutputRows(review, move: ownedMove),
          DetailRow(label: 'Fee', value: amount(review.feeZat)),
        ],
      ),
      sectionGap,
      Section(
        label: ScreenCopy.expiry,
        footer: review.scope is DependentSpendScope
            ? '${ScreenCopy.offlineChainLimit} ${ScreenCopy.scheduleDetail}'
            : null,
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
    ];
  }

  List<Widget> _shieldedDetails(
    BuildContext context,
    ShieldedRoundReview review,
  ) {
    final amount = review.network.amount;
    final notes = review.fundedNotes;
    final switching = review.keySwitch;
    Widget value(int zat, String? caption) => Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(amount(zat)),
        if (caption != null)
          Text(
            caption,
            textAlign: TextAlign.end,
            style: context.type.callout.copyWith(
              color: context.colors.inkSecondary,
            ),
          ),
      ],
    );
    return [
      _pools(
        context,
        DefaultTextStyle(
          style: context.type.headline.copyWith(color: context.colors.ink),
          child: ReviewPoolFlow.shielded(review),
        ),
        exposure: review.orchardReleasedZat > 0
            ? ScreenCopy.crossPoolDisclosure
            : null,
        selfUpgrade: review.selfUpgrade,
      ),
      sectionGap,
      Section(
        label: 'Amounts',
        children: [
          if (review.hybridEncrypted)
            const DetailRow(label: 'Encryption', value: 'Hybrid PQ'),
          DetailRow(
            crossAxisAlignment: WrapCrossAlignment.start,
            label: switching ? 'Inputs · old keys' : 'Inputs',
            valueContent: value(
              review.inputZat,
              notes == 1 ? '1 note' : '$notes notes',
            ),
          ),
          if (review.orchardReleasedZat > 0)
            DetailRow(
              label: ScreenCopy.releasedFromOrchard,
              value: amount(review.orchardReleasedZat),
            ),
          for (final recipient in review.recipients) ...[
            DetailRow(
              label: ScreenCopy.toRecipient,
              value: amount(recipient.amountZat),
              below: AddressBlock(recipient.address),
            ),
            for (final (index, zat) in review.splitAmountsZat.indexed)
              DetailRow(
                label: 'Recipient note ${index + 1}',
                value: amount(zat),
              ),
            if (recipient.memo case final memo?)
              DetailRow(
                label: ScreenCopy.memo,
                below: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ReviewMemoText(memo),
                    if (review.splitAmountsZat.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        ScreenCopy.firstNoteCarriesMemo,
                        style: context.type.callout.copyWith(
                          color: context.colors.inkSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
          DetailRow(
            crossAxisAlignment: WrapCrossAlignment.start,
            label: switching && !review.selfUpgrade
                ? 'Moved to new keys'
                : 'Returned to this vault',
            valueContent: value(
              review.returnedZat,
              switching ? 'Your new keys' : null,
            ),
          ),
          DetailRow(
            crossAxisAlignment: WrapCrossAlignment.start,
            label: 'Tx fee',
            valueContent: value(
              review.feeZat,
              review.ruleMinFeeZat == review.feeZat ? 'Rule minimum' : null,
            ),
          ),
          DetailRow(
            label: 'Total leaving',
            value: amount(review.totalLeavingZat),
            emphasis: true,
          ),
        ],
      ),
      sectionGap,
      Section(
        label: 'Transaction',
        footer: 'Vault checks that change belongs to you and padding memos are empty. It warns about unusual fees. Offline, it cannot check whether this covers your full wallet balance.',
        children: [
          DetailRow(
            label: 'Request',
            value: switching ? 'NU9 Key Switch (v7)' : 'Shielded payment (v7)',
          ),
          DetailRow(label: 'JoinSplits', value: '${review.joinSplits}'),
          DetailRow(
            label: ScreenCopy.expiry,
            value: 'Block ${formatBlockHeight(review.expiryHeight)}',
          ),
        ],
      ),
    ];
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
