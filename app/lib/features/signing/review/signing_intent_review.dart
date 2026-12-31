import 'review_exposure.dart';
import '../../../core/design/widgets/review_currency.dart';
import '../../../core/design/widgets/vault_identity.dart';

import 'package:material_ui/material_ui.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_memo.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart'
    show DetailRow, PayeeCard, Section, sectionGap;
import '../../../core/design/widgets/vault_components.dart';
import 'review_action_amount.dart';
import 'review_inline_warnings.dart';
import 'review_layout.dart';
import 'sapling_payment_chip.dart';
import 'review_presentation.dart' show memoDirectionalText;
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import 'review_pool_flow.dart';
import 'owned_move_presentation.dart';

part 'signing_intent_rows.dart';

// Owned zero-value padding remains in the frozen facts and details, but is
// not a destination for a validated self-only Sapling move.
Iterable<SpendOutput> _primaryOutputs(SpendReview review) =>
    review.isShieldedSaplingMove
    ? review.outputs.where((output) => output.amountZat > 0)
    : review.paymentDestinations;

/// Count unbounded payments before approval. Heights stay in member details.
String? reviewExpiryWarning(List<SpendReview> spends) {
  final count = spends.where((spend) => spend.expiryHeight == 0).length;
  if (count == 0) return null;
  return spends.length == 1
      ? ScreenCopy.noExpiry
      : ScreenCopy.batchNoExpiry(count);
}

/// A move has no separate recipient card to carry its message.
Iterable<Widget> reviewMoveMemoRows(List<SpendReview> spends) sync* {
  // Only collapse byte-identical messages here. Details retain every output.
  final seen = <String>{};
  for (final spend in spends) {
    for (final output in spend.outputs) {
      final memo = output.memo;
      if (memo == null || memo.kind == ReviewMemoKind.empty) continue;
      if (!seen.add(memo.hex)) continue;
      final text = memo.kind == ReviewMemoKind.arbitrary
          ? ScreenCopy.memoDataDetails
          : memo.decodedText;
      if (text != null && text.isNotEmpty) yield ReviewMessageRow(value: text);
    }
  }
}

List<Widget> _expiryAndTotalRows({
  required List<SpendReview> spends,
  required int debitZat,
  required SpendNetwork network,
}) => [
  if (reviewExpiryWarning(spends) case final expiry?)
    DetailRow(label: ScreenCopy.expiry, value: expiry),
  VaultIdentifiedSemantics(
    identifier: VaultSemanticIds.reviewTotalDebit,
    child: DetailRow(
      label: 'Total leaving',
      value: network.amount(debitZat),
      emphasis: true,
    ),
  ),
];

/// Shared presentation of the already-frozen native review. It neither changes
/// the request nor infers address type, ownership, or totals from an address.
class SigningIntentReview extends StatelessWidget {
  const SigningIntentReview({
    super.key,
    required this.amountZat,
    required this.action,
    required this.accountName,
    this.roundReview,
    this.review,
    this.isPassphraseWallet = false,
    required this.onOpenDetails,
    this.walletName,
    this.connectionWarning,
    this.terminalChangeIndexUnusual,
    this.memberCoinFunding,
    this.memberAmounts,
    this.showOwnedPaymentRecipient = false,
  }) : assert(
         review == null || memberAmounts != null,
         'A member review presents its Rust member amounts.',
       );
  final int amountZat;
  final String action;
  final AccountDisplayName accountName;
  final NativeSigningRoundReview? roundReview;
  final String? walletName;
  final Widget? connectionWarning;

  /// The frozen native member flag excludes intermediate change outputs.
  final bool? terminalChangeIndexUnusual;
  final CoinFunding? memberCoinFunding;

  /// Rust's amounts for [review]; a round review carries its own.
  final MemberReviewAmounts? memberAmounts;

  /// A batch member still shows its payment destination when it is owned.
  final bool showOwnedPaymentRecipient;
  final SpendReview? review;
  final bool isPassphraseWallet;
  final VoidCallback onOpenDetails;

  @override
  Widget build(BuildContext context) => ReviewCurrency(
    network: roundReview?.network ?? review!.network,
    child: Builder(builder: _build),
  );
  Widget _build(BuildContext context) {
    final round = roundReview;
    final shielded = round?.shielded;
    final changeLabel = shielded?.keySwitch == true
        ? 'Moved to new keys'
        : ScreenCopy.change;
    final network = round?.network ?? review!.network;
    final spends = <SpendReview>[
      ?review,
      if (round?.isPayment == true)
        for (final member in round!.members) member.review.review,
    ];
    final outputs = <SpendOutput>[
      if (round?.isPayment == true)
        for (final member in round!.members)
          for (final output in _primaryOutputs(member.review.review))
            if (!round.isIntermediateOutput(member.ordinal, output)) output,
      if (review != null) ..._primaryOutputs(review!),
    ];
    // Rust's owned change outside the shown recipients and verified
    // intermediates. A shielded Sapling move already shows its owned outputs.
    final internalChange =
        shielded?.returnedZat ??
        (review != null
            ? memberAmounts!.unlistedChangeZat
            : round?.isPayment == true
            ? round!.presentation.unlistedChangeZat
            : 0);
    // Exclude only intermediates identified by the frozen native round. Final
    // owned destinations stay visible; dependencies remain in the details.
    if (outputs.isEmpty && round?.isPayment == true) {
      for (final member in round!.members) {
        outputs.addAll(
          member.review.review.internalOutputs.where(
            (output) => !round.isIntermediateOutput(member.ordinal, output),
          ),
        );
      }
    }
    if (outputs.isEmpty && review != null) {
      outputs.addAll(review!.internalOutputs);
    }
    final recipients = <_Recipient>[
      if (shielded != null)
        for (final output in shielded.recipients)
          _Recipient(
            address: output.address,
            transparentAlias: null,
            type: ScreenCopy.shieldedAddress,
            amountZat: output.amountZat,
            memo: output.memo,
          ),
      for (final output in outputs)
        _Recipient(
          address: output.address,
          transparentAlias: output.transparentAlias,
          type: _addressType(output.addressKind),
          addressKind: output.addressKind,
          poolLabel: _poolLabel(output.pool),
          amountZat: output.amountZat,
          public: output.pool == SpendPool.transparent,
          memo: output.memo?.kind == ReviewMemoKind.arbitrary
              ? ScreenCopy.memoDataDetails
              : output.memo?.decodedText,
          owned:
              output.role == SpendOutputRole.ownedExternalPayment ||
              output.role == SpendOutputRole.ownedInternal,
          claimedOwn: output.role == SpendOutputRole.claimedOwnPayment,
        ),
    ];
    final cardRecipients =
        recipients.length > 1 ||
        (round?.isPayment == true && round!.members.length > 1);
    final fee = round?.feeZat ?? review!.feeZat;
    final feeWarning = round != null && !round.isVoting
        ? NetworkFeeWarning.forRound(round)
        : review?.feeAboveStandard == true
        ? const NetworkFeeWarning()
        : null;
    final changeIndexUnusual = (round?.isPayment == true
        ? round!.changeIndexUnusual
        : terminalChangeIndexUnusual ?? review?.changeIndexUnusual ?? false);
    final debit = round?.totalLeavingZat ?? review!.externalDebitZat;
    final exposure = shielded == null
        ? reviewExposure(spends, round: round)
        : null;
    final internalOnly =
        ((round?.isPayment == true &&
            round!.members.every(
              (member) => member.review.review.paymentDestinations.every(
                (output) => output.role != SpendOutputRole.externalPayment,
              ),
            )) ||
        (review != null &&
            review!.paymentDestinations.every(
              (output) => output.role != SpendOutputRole.externalPayment,
            )));
    final singlePayment =
        (action == ScreenCopy.youSend || showOwnedPaymentRecipient) &&
        !cardRecipients &&
        recipients.length == 1 &&
        (!recipients.single.owned ||
            (spends.length == 1 &&
                spends.single.hasSaplingSpends &&
                recipients.single.public)) &&
        (spends.length == 1 || shielded != null);
    final change = !singlePayment
        ? 0
        : shielded != null
        ? shielded.returnedZat
        : review != null
        ? memberAmounts!.changeZat
        : round!.members.single.amounts.changeZat;
    final ownedDestinations = reviewProvesOwnedDestinations(spends);
    final privacy = internalOnly && action == ScreenCopy.youMove
        ? ScreenCopy.movedWithinWallet
        : internalOnly ||
              (recipients.isNotEmpty && recipients.every((r) => r.owned))
        ? ScreenCopy.staysInWallet
        : ScreenCopy.privateIntent;
    if (ownedDestinations && !(singlePayment && showOwnedPaymentRecipient)) {
      final sourcePools = {
        for (final spend in spends)
          for (final pool in spend.poolBalances)
            if (pool.inputZat > 0) pool.pool,
      };
      final destinationPools = {
        for (final spend in spends)
          for (final pool in spend.poolBalances)
            if (pool.outputZat > 0) pool.pool,
      };
      final showMoves =
          destinationPools.contains(SpendPool.transparent) ||
          sourcePools.length != destinationPools.length ||
          sourcePools.any((pool) => !destinationPools.contains(pool));
      return SigningReviewLayout(
        value: VaultIdentifiedSemantics(
          key: const ValueKey('verified-value-source'),
          identifier: VaultSemanticIds.reviewSource,
          child: ReviewActionAmount(
            action: action,
            amountZat: amountZat,
            centered: true,
            verticalPadding: 24,
            caption: round != null && round.memberCount > 1
                ? ScreenCopy.transactionCount(round.memberCount)
                : null,
          ),
        ),
        warnings: [
          ?connectionWarning,
          if (exposure != null) ...[
            Note(exposure, tone: NoteTone.warn),
            sectionGap,
          ] else
            const SizedBox(height: 24),
        ],
        keyRows: [
          Section(
            children: [
              if (showMoves)
                DetailRow(
                  label: 'Moves',
                  mergeSemantics: false,
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  valueContent: ReviewPoolFlow(
                    reviews: spends.toList(),
                    round: round,
                    memberCoinFunding: memberCoinFunding,
                  ),
                ),
              ReviewFactWithWarning(
                fact: DetailRow(
                  label: 'Stays in',
                  crossAxisAlignment: WrapCrossAlignment.center,
                  valueContent: VaultIdentityValue(
                    inheritNameStyle: true,
                    fallbackName: walletName ?? accountName.signingLabel,
                  ),
                ),
                warning: changeIndexUnusual
                    ? const ChangeIndexUnusualWarning()
                    : null,
              ),
              if ((round?.network ?? review!.network) == SpendNetwork.testnet)
                const DetailRow(
                  label: ScreenCopy.networkLabel,
                  value: ScreenCopy.zcashTestnet,
                ),
              ...reviewMoveMemoRows(spends),
              ReviewFactWithWarning(
                fact: DetailRow(label: 'Tx fee', value: network.amount(fee)),
                warning: feeWarning,
              ),
              ..._expiryAndTotalRows(
                network: network,
                spends: spends,
                debitZat: debit,
              ),
            ],
          ),
          // Signing proves only the post-quantum outputs claimed as this
          // vault's; an external post-quantum recipient is not checked.
          if (recipients.any((recipient) => recipient.claimedOwn)) ...[
            sectionGap,
            const Note(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
          ],
        ],
        details: ReviewDetailsEntry.transaction(onPressed: onOpenDetails),
      );
    }
    if (singlePayment) {
      final recipient = recipients.single;
      return SigningReviewLayout(
        value: VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.reviewSource,
          child: Column(
            children: [
              if (saplingPaymentChip(spends) case final chip?) ...[
                chip,
                const SizedBox(height: 8),
              ],
              Semantics(
                container: true,
                excludeSemantics: true,
                label: [
                  ScreenCopy.actionAmount(action, network.amount(amountZat)),
                ].join('\n'),
                child: ReviewActionAmount(
                  action: action,
                  amountZat: amountZat,
                  centered: true,
                ),
              ),
            ],
          ),
        ),
        warnings: [
          ?connectionWarning,
          if (connectionWarning == null) const SizedBox(height: 24),
          if (exposure != null) ...[Note.caution(exposure), sectionGap],
        ],
        keyRows: [
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewOutputSummary(0),
            child: PayeeCard(
              kind: shielded?.hybridEncrypted == true
                  ? 'Hybrid PQ shielded'
                  : recipient.owned
                  ? ScreenCopy.verifiedThisAccount
                  // The card names a claimed own address; signing proves the claim.
                  : recipient.claimedOwn
                  ? ScreenCopy.paymentToOwnAddress
                  : recipient.addressKind == SpendAddressKind.quantumSafe
                  ? ScreenCopy.postQuantumAddress
                  : recipient.addressKind == SpendAddressKind.tex
                  ? ScreenCopy.texAddress
                  : recipient.public
                  ? ScreenCopy.transparentAddress
                  : ScreenCopy.shieldedAddress,
              address: recipient.address,
              transparentAlias: recipient.transparentAlias,
              transparent: recipient.public,
              postQuantum:
                  recipient.addressKind == SpendAddressKind.quantumSafe,
              addressKey: const ValueKey('verified-value-output-address-0'),
              addressIdentifier: VaultSemanticIds.reviewOutputAddress(0),
            ),
          ),
          sectionGap,
          Section(
            children: [
              ReviewMessageRow(value: recipient.memo ?? ScreenCopy.intentNone),
              if ((round?.network ?? review!.network) == SpendNetwork.testnet)
                const DetailRow(
                  label: ScreenCopy.networkLabel,
                  value: ScreenCopy.zcashTestnet,
                ),
              ReviewFactWithWarning(
                fact: DetailRow(label: 'Tx fee', value: network.amount(fee)),
                warning: feeWarning,
              ),
              ReviewFactWithWarning(
                fact: DetailRow(
                  label: changeLabel,
                  value: network.amount(change),
                ),
                warning: changeIndexUnusual
                    ? const ChangeIndexUnusualWarning()
                    : null,
              ),
              ..._expiryAndTotalRows(
                network: network,
                spends: spends,
                debitZat: debit,
              ),
            ],
          ),
          // Signing proves only the post-quantum outputs claimed as this
          // vault's; an external post-quantum recipient is not checked.
          if (recipients.any((recipient) => recipient.claimedOwn)) ...[
            sectionGap,
            const Note(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
          ],
        ],
        details: ReviewDetailsEntry.transaction(onPressed: onOpenDetails),
      );
    }
    return SigningReviewLayout(
      value: VaultIdentifiedSemantics(
        key: const ValueKey('verified-value-source'),
        identifier: VaultSemanticIds.reviewSource,
        child: ReviewActionAmount(
          action: action,
          amountZat: amountZat,
          centered: true,
          caption: round != null && round.memberCount > 1
              ? ScreenCopy.transactionCount(round.memberCount)
              : null,
        ),
      ),
      warnings: [
        ?connectionWarning,
        if (connectionWarning == null) const SizedBox(height: 24),
        if (exposure != null) ...[
          Note.caution(exposure),
          sectionGap,
        ] else if (internalOnly) ...[
          Note(privacy),
          sectionGap,
        ],
      ],
      keyRows: [
        for (final (index, recipient) in recipients.indexed) ...[
          VaultIdentifiedSemantics(
            key: ValueKey('verified-value-output-summary-$index'),
            identifier: VaultSemanticIds.reviewOutputSummary(index),
            child: PayeeCard(
              kind: shielded?.hybridEncrypted == true
                  ? 'Hybrid PQ shielded'
                  : recipient.owned
                  ? ScreenCopy.verifiedThisAccount
                  // The card names a claimed own address; signing proves the claim.
                  : recipient.claimedOwn
                  ? ScreenCopy.paymentToOwnAddress
                  : recipient.addressKind == SpendAddressKind.quantumSafe
                  ? ScreenCopy.postQuantumAddress
                  : recipient.addressKind == SpendAddressKind.tex
                  ? ScreenCopy.texAddress
                  : recipient.public
                  ? ScreenCopy.transparentAddress
                  : ScreenCopy.shieldedAddress,
              address: recipient.address,
              transparentAlias: recipient.transparentAlias,
              transparent: recipient.public,
              postQuantum:
                  recipient.addressKind == SpendAddressKind.quantumSafe,
              addressIdentifier: VaultSemanticIds.reviewOutputAddress(index),
              amount: switch (recipient.amountZat) {
                null => null,
                final value => DetailRow(
                  label: recipient.owned
                      ? ScreenCopy.backToYou
                      : recipient.claimedOwn
                      ? ScreenCopy.toOwnAddress
                      : ScreenCopy.toRecipient,
                  value: network.amount(value),
                ),
              },
              message: ReviewMessageRow(
                value: recipient.memo ?? ScreenCopy.intentNone,
              ),
            ),
          ),
          sectionGap,
        ],
        Section(
          children: [
            if ((round?.network ?? review!.network) == SpendNetwork.testnet)
              const DetailRow(
                label: ScreenCopy.networkLabel,
                value: ScreenCopy.zcashTestnet,
              ),
            ReviewFactWithWarning(
              fact: DetailRow(
                label: spends.length > 1 ? 'Total fees' : 'Tx fee',
                value: network.amount(fee),
              ),
              warning: feeWarning,
            ),
            if (internalChange > 0 ||
                changeIndexUnusual ||
                (spends.length == 1 && !internalOnly))
              ReviewFactWithWarning(
                fact: DetailRow(
                  label: changeLabel,
                  value: network.amount(internalChange),
                ),
                warning: changeIndexUnusual
                    ? const ChangeIndexUnusualWarning()
                    : null,
              ),
            ..._expiryAndTotalRows(
              network: network,
              spends: spends,
              debitZat: debit,
            ),
          ],
        ),
        // Signing proves only the post-quantum outputs claimed as this
        // vault's; an external post-quantum recipient is not checked.
        if (recipients.any((recipient) => recipient.claimedOwn)) ...[
          sectionGap,
          const Note(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
        ],
      ],
      details: ReviewDetailsEntry.transaction(onPressed: onOpenDetails),
    );
  }
}

String _poolLabel(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};

String _addressType(SpendAddressKind kind) => switch (kind) {
  SpendAddressKind.unified => ScreenCopy.unifiedAddress,
  SpendAddressKind.transparent => ScreenCopy.transparentAddress,
  SpendAddressKind.tex => ScreenCopy.texAddress,
  SpendAddressKind.sapling => ScreenCopy.saplingAddress,
  SpendAddressKind.quantumSafe => ScreenCopy.postQuantumAddress,
};

class _Recipient {
  const _Recipient({
    required this.address,
    required this.transparentAlias,
    required this.type,
    this.amountZat,
    this.poolLabel,
    this.addressKind,
    this.public = false,
    this.owned = false,
    this.claimedOwn = false,
    this.memo,
  });
  final String address, type;
  final String? transparentAlias;
  final int? amountZat;

  /// A post-quantum output named as this vault's; signing proves the key.
  final bool claimedOwn;
  final bool public, owned;
  final String? memo;
  final String? poolLabel;
  final SpendAddressKind? addressKind;
}
