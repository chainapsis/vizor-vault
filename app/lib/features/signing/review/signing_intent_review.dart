import 'package:material_ui/material_ui.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/review_format.dart';
import '../../../core/review/review_memo.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/widgets/balanced_title.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/note.dart';
import '../../../core/design/widgets/review_parts.dart'
    show
        ChipTone,
        DetailRow,
        DetailsLink,
        KindChip,
        KindRow,
        PayeeCard,
        Section,
        sectionGap;
import '../../../core/design/widgets/vault_components.dart';
import '../../wallet/widgets/passphrase_wallet_badge.dart';
import 'review_route.dart';
import 'sapling_payment_chip.dart';
import 'review_presentation.dart' show memoDirectionalText;
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import 'verified_value_flow.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/pool_badge.dart';
import 'owned_move_presentation.dart';

// Owned zero-value padding remains in the frozen facts and details, but is
// not a destination for a validated self-only Sapling move.
Iterable<SpendOutput> _primaryOutputs(SpendReview review) =>
    review.isShieldedSaplingMove
    ? review.outputs.where((output) => output.amountZat > 0)
    : review.paymentDestinations;

/// Shared presentation of the already-frozen native review. It neither changes
/// the request nor infers address type, ownership, or totals from an address.
class SigningIntentReview extends StatelessWidget {
  const SigningIntentReview({
    super.key,
    required this.amountZat,
    required this.action,
    required this.detailsContent,
    required this.accountName,
    this.roundReview,
    this.review,
    this.detailsIncludeAccount = true,
    this.isPassphraseWallet = false,
    this.onOpenDetails,
    this.walletName,
    this.connectionWarning,
  });
  final int amountZat;
  final String action;
  final AccountDisplayName accountName;
  final NativeSigningRoundReview? roundReview;
  final String? walletName;
  final Widget? connectionWarning;
  final SpendReview? review;
  final Widget detailsContent;
  final bool detailsIncludeAccount;
  final bool isPassphraseWallet;
  final ValueChanged<Widget>? onOpenDetails;

  @override
  Widget build(BuildContext context) {
    final round = roundReview;
    final voting = round?.voting;
    final spends = <SpendReview>[
      ?review,
      if (round?.isPayment == true)
        for (final member in round!.members) member.review.review,
    ];
    final outputs = <SpendOutput>[
      if (round?.isPayment == true)
        for (final member in round!.members)
          for (final output in _primaryOutputs(member.review.review))
            if (!round.isIntermediateOutput(member.globalOrdinal, output))
              output,
      if (review != null) ..._primaryOutputs(review!),
    ];
    // Exclude only intermediates identified by the frozen native round. Final
    // owned destinations stay visible; dependencies remain in the details.
    if (outputs.isEmpty && round?.isPayment == true) {
      for (final member in round!.members) {
        outputs.addAll(
          member.review.review.internalOutputs.where(
            (output) =>
                !round.isIntermediateOutput(member.globalOrdinal, output),
          ),
        );
      }
    }
    if (outputs.isEmpty && review != null) {
      outputs.addAll(review!.internalOutputs);
    }
    final recipients = <_Recipient>[
      for (final output in outputs)
        _Recipient(
          address: output.address,
          type: _addressType(output.addressKind),
          addressKind: output.addressKind,
          poolLabel: _poolLabel(output.pool),
          amountZat: output.amountZat,
          public: output.pool == SpendPool.transparent,
          memo: output.memo,
          owned: output.role != SpendOutputRole.externalPayment,
        ),
      if (voting != null)
        _Recipient(
          address: voting.hotkeyAddress,
          type: ScreenCopy.votingAuthority,
        ),
    ];
    final cardRecipients =
        recipients.length > 1 ||
        (round?.isPayment == true && round!.members.length > 1);
    final fee = voting != null
        ? null
        : round?.isPayment == true
        ? round!.feeZat
        : review!.feeZat;
    final feeAboveStandard =
        voting == null &&
        (round?.isPayment == true
            ? round!.feeAboveStandard
            : review!.feeAboveStandard);
    final changeIndexUnusual =
        voting == null &&
        (round?.isPayment == true
            ? round!.changeIndexUnusual
            : review?.changeIndexUnusual ?? false);
    final noExpiry =
        voting == null && spends.any((spend) => spend.expiryHeight == 0);
    final debit = voting != null
        ? null
        : round?.isPayment == true
        ? round!.totalLeavingZat
        : review!.externalDebitZat;
    final publicCount = recipients
        .where((recipient) => recipient.public)
        .length;
    final publicRecipient = publicCount > 0;
    final recipientPrivacyCaution = ScreenCopy.recipientPrivacyCaution(
      publicCount,
      movesSaplingToIronwood: spends.any(
        (spend) => spend.movesSaplingToIronwood,
      ),
    );
    final publicInput = spends.any(
      (spend) =>
          spend.transparentInputs.isNotEmpty ||
          spend.internalOutputs.any(
            (output) => output.pool == SpendPool.transparent,
          ),
    );
    final crossPool = spends.any(
      (spend) =>
          spend.poolBalances.where((pool) => pool.netZat != 0).length > 1,
    );
    final internalOnly =
        voting == null &&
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
        action == ScreenCopy.youSend &&
        !cardRecipients &&
        recipients.length == 1 &&
        (!recipients.single.owned ||
            (spends.length == 1 &&
                spends.single.hasSaplingSpends &&
                recipients.single.public)) &&
        spends.length == 1 &&
        (round == null ||
            round.roundCount == 1 ||
            (onOpenDetails != null && round.intermediates.isEmpty)) &&
        voting == null;
    final hasOneTimeInput =
        singlePayment &&
        spends.single.inputs.any(
          (input) =>
              input.authorization == SpendInputAuthorization.required &&
              input.addressSource == SpendInputAddressSource.oneTime,
        );
    final change = singlePayment
        ? spends.single.outputs
              .where((output) => output.role == SpendOutputRole.ownedInternal)
              .fold<int>(0, (total, output) => total + output.amountZat)
        : 0;
    final ownedDestinations =
        voting == null && reviewProvesOwnedDestinations(spends);
    final privacy = voting != null
        ? ScreenCopy.noFundsSent
        : internalOnly
        ? !ownedDestinations && action == ScreenCopy.youMove
              ? ScreenCopy.movedWithinWallet
              : publicInput
              ? ScreenCopy.retainedPublicInputPrivacy
              : crossPool
              ? ScreenCopy.retainedCrossPoolPrivacy
              : action == ScreenCopy.youMove
              ? ScreenCopy.movedWithinWallet
              : ScreenCopy.staysInWallet
        : publicInput
        ? ScreenCopy.publicInputPrivacy
        : crossPool
        ? ScreenCopy.crossPoolPrivacy
        : recipients.isNotEmpty &&
              recipients.every((recipient) => recipient.owned)
        ? ScreenCopy.staysInWallet
        : ScreenCopy.privateIntent;
    if (voting == null && onOpenDetails != null && ownedDestinations) {
      final sourcePools = {
        for (final spend in spends)
          for (final pool in spend.poolBalances)
            if (pool.inputZat > 0) pool.pool,
      };
      final destinationPools = {
        for (final output in outputs)
          if (output.amountZat > 0) output.pool,
      };
      final showMoves =
          destinationPools.contains(SpendPool.transparent) ||
          sourcePools.length != destinationPools.length ||
          sourcePools.any((pool) => !destinationPools.contains(pool));
      Widget poolTag(SpendPool pool) => DecoratedBox(
        decoration: BoxDecoration(
          color: pool == SpendPool.transparent
              ? context.colors.warnSoft
              : context.colors.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: PoolBadge(
            shielded: pool != SpendPool.transparent,
            label: _poolLabel(pool),
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VaultIdentifiedSemantics(
            key: const ValueKey('verified-value-source'),
            identifier: VaultSemanticIds.reviewSource,
            child: ReviewActionAmount(
              action: action,
              amountZat: amountZat,
              centered: true,
              caption: round != null && round.members.length > 1
                  ? ScreenCopy.transactionCount(round.members.length)
                  : null,
            ),
          ),
          ?connectionWarning,
          if (isPassphraseWallet) const Align(child: PassphraseWalletBadge()),
          if (recipientPrivacyCaution != null || publicInput || crossPool) ...[
            Note(recipientPrivacyCaution ?? privacy, tone: NoteTone.warn),
            sectionGap,
          ] else
            const SizedBox(height: 24),
          Section(
            children: [
              if (showMoves)
                DetailRow(
                  label: 'Moves',
                  valueContent: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final pool in sourcePools) poolTag(pool),
                      Icon(
                        VaultIcons.arrowForward,
                        size: 20,
                        semanticLabel: ScreenCopy.to,
                      ),
                      for (final pool in destinationPools) poolTag(pool),
                    ],
                  ),
                ),
              DetailRow(
                label: 'Stays in',
                value:
                    walletName ??
                    (isPassphraseWallet
                        ? ModelCopy.account0
                        : accountName.signingLabel),
              ),
              if ((round?.network ?? review!.network) == SpendNetwork.testnet)
                const DetailRow(
                  label: ScreenCopy.networkLabel,
                  value: ScreenCopy.zcashTestnet,
                ),
              for (final spend in spends)
                for (final output in spend.outputs)
                  if (output.memo case final memo?
                      when memo.kind != ReviewMemoKind.empty)
                    if (memo.kind == ReviewMemoKind.arbitrary ||
                        (memo.decodedText?.isNotEmpty ?? false))
                      ReviewMessageRow(
                        value: memo.kind == ReviewMemoKind.arbitrary
                            ? ScreenCopy.memoDataDetails
                            : memo.decodedText!,
                      ),
              Column(
                children: [
                  DetailRow(label: 'Tx fee', value: formatZat(fee!)),
                  if (feeAboveStandard)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: NetworkFeeWarning(),
                    ),
                ],
              ),
              if (noExpiry)
                const DetailRow(
                  label: ScreenCopy.expiry,
                  value: ScreenCopy.noExpiry,
                ),
              VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.reviewTotalDebit,
                child: DetailRow(
                  label: 'Total leaving',
                  value: formatZat(debit!),
                  emphasis: true,
                ),
              ),
            ],
          ),
          if (changeIndexUnusual) const ChangeIndexUnusualWarning(),
          const SizedBox(height: 8),
          DetailsLink(
            label: ScreenCopy.transactionDetails,
            identifier: VaultSemanticIds.reviewTransactionDetails,
            onPressed: () => onOpenDetails!(detailsContent),
          ),
        ],
      );
    }
    if (singlePayment && onOpenDetails != null) {
      final recipient = recipients.single;
      final spend = spends.single;
      final selectedAlias =
          walletName ??
          (isPassphraseWallet ? ModelCopy.account0 : accountName.signingLabel);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VaultIdentifiedSemantics(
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
                    ScreenCopy.actionAmount(action, formatZat(amountZat)),
                    '${ScreenCopy.fromPrefix}$selectedAlias',
                    if (spend.network == SpendNetwork.testnet)
                      ' · ${ScreenCopy.zcashTestnet}',
                  ].join('\n'),
                  child: ReviewActionAmount(
                    action: action,
                    amountZat: amountZat,
                    centered: true,
                  ),
                ),
                if (spend.network == SpendNetwork.testnet)
                  ExcludeSemantics(
                    child: Text(
                      '$selectedAlias · ${ScreenCopy.zcashTestnet}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
          if (isPassphraseWallet) const Align(child: PassphraseWalletBadge()),
          ?connectionWarning,
          if (connectionWarning == null) const SizedBox(height: 24),
          if (recipientPrivacyCaution != null || publicInput || crossPool) ...[
            VaultCautionCard(text: recipientPrivacyCaution ?? privacy),
            sectionGap,
          ],
          VaultIdentifiedSemantics(
            identifier: VaultSemanticIds.reviewOutputSummary(0),
            child: PayeeCard(
              kind: recipient.public
                  ? ScreenCopy.transparentAddress
                  : ScreenCopy.shieldedAddress,
              address: recipient.address,
              transparent: recipient.public,
              addressKey: const ValueKey('verified-value-output-address-0'),
              addressIdentifier: VaultSemanticIds.reviewOutputAddress(0),
            ),
          ),
          sectionGap,
          Section(
            children: [
              if (hasOneTimeInput)
                const KindRow(
                  ScreenCopy.oneTimeAddress,
                  caveat: 'Experimental',
                ),
              ReviewMessageRow(
                value: recipient.memo?.kind == ReviewMemoKind.arbitrary
                    ? ScreenCopy.memoDataDetails
                    : recipient.memo?.decodedText ?? ScreenCopy.intentNone,
              ),
              if (round != null && round.roundCount > 1)
                DetailRow(label: ScreenCopy.signingWith, value: selectedAlias),
              DetailRow(label: 'Tx fee', value: formatZat(fee!)),
              if (feeAboveStandard) const NetworkFeeWarning(),
              DetailRow(label: 'Change · yours', value: formatZat(change)),
              if (noExpiry)
                const DetailRow(
                  label: ScreenCopy.expiry,
                  value: ScreenCopy.noExpiry,
                ),
              VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.reviewTotalDebit,
                child: DetailRow(
                  label: 'Total leaving',
                  value: formatZat(debit!),
                  emphasis: true,
                ),
              ),
            ],
          ),
          if (changeIndexUnusual) const ChangeIndexUnusualWarning(),
          const SizedBox(height: 8),
          DetailsLink(
            label: ScreenCopy.transactionDetails,
            identifier: VaultSemanticIds.reviewTransactionDetails,
            onPressed: () => onOpenDetails!(detailsContent),
          ),
        ],
      );
    }
    if (voting == null && onOpenDetails != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VaultIdentifiedSemantics(
            key: const ValueKey('verified-value-source'),
            identifier: VaultSemanticIds.reviewSource,
            child: ReviewActionAmount(
              action: action,
              amountZat: amountZat,
              centered: true,
              caption: round != null && round.members.length > 1
                  ? ScreenCopy.transactionCount(round.members.length)
                  : null,
            ),
          ),
          ?connectionWarning,
          if (isPassphraseWallet) const Align(child: PassphraseWalletBadge()),
          if (recipientPrivacyCaution != null ||
              internalOnly ||
              publicInput ||
              crossPool) ...[
            Note(
              recipientPrivacyCaution ?? privacy,
              tone: publicRecipient || publicInput || crossPool
                  ? NoteTone.warn
                  : NoteTone.info,
            ),
            sectionGap,
          ],
          for (final (index, recipient) in recipients.indexed) ...[
            VaultIdentifiedSemantics(
              key: ValueKey('verified-value-output-summary-$index'),
              identifier: VaultSemanticIds.reviewOutputSummary(index),
              child: PayeeCard(
                kind: recipient.owned
                    ? ScreenCopy.verifiedThisAccount
                    : recipient.public
                    ? ScreenCopy.transparentAddress
                    : ScreenCopy.shieldedAddress,
                address: recipient.address,
                transparent: recipient.public,
                addressIdentifier: VaultSemanticIds.reviewOutputAddress(index),
              ),
            ),
            sectionGap,
            Section(
              children: [
                if (recipient.amountZat case final value?)
                  DetailRow(
                    label: recipient.owned
                        ? ScreenCopy.backToYou
                        : ScreenCopy.toRecipient,
                    value: formatZat(value),
                  ),
                ReviewMessageRow(
                  value: recipient.memo?.kind == ReviewMemoKind.arbitrary
                      ? ScreenCopy.memoDataDetails
                      : recipient.memo?.decodedText ?? ScreenCopy.intentNone,
                ),
              ],
            ),
            sectionGap,
          ],
          Section(
            children: [
              if (internalOnly) const KindRow(ScreenCopy.move),
              DetailRow(
                label: ScreenCopy.signingWith,
                value:
                    walletName ??
                    (isPassphraseWallet
                        ? ModelCopy.account0
                        : accountName.signingLabel),
              ),
              DetailRow(
                label: ScreenCopy.networkLabel,
                value:
                    (round?.network ?? review!.network) == SpendNetwork.testnet
                    ? ScreenCopy.zcashTestnet
                    : ScreenCopy.zcashMainnet,
              ),
              DetailRow(label: 'Tx fee', value: formatZat(fee!)),
              if (feeAboveStandard) const NetworkFeeWarning(),
              if (noExpiry)
                const DetailRow(
                  label: ScreenCopy.expiry,
                  value: ScreenCopy.noExpiry,
                ),
              VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.reviewTotalDebit,
                child: DetailRow(
                  label: 'Total leaving',
                  value: formatZat(debit!),
                  emphasis: true,
                ),
              ),
            ],
          ),
          if (changeIndexUnusual) const ChangeIndexUnusualWarning(),
          sectionGap,
          DetailsLink(
            label: ScreenCopy.transactionDetails,
            identifier: VaultSemanticIds.reviewTransactionDetails,
            onPressed: () => onOpenDetails!(detailsContent),
          ),
        ],
      );
    }
    final alias = isPassphraseWallet
        ? ModelCopy.account0
        : accountName.customLabel ?? ModelCopy.account0;
    final text = Theme.of(context).textTheme;
    final heading = Theme.of(context).colorScheme.onSurface;
    final paymentCollection =
        cardRecipients &&
        action == ScreenCopy.youSend &&
        amountZat > 0 &&
        (round == null || round.intermediates.isEmpty);
    final shielding = spends.length == 1 && round?.allMembersShielding == true;
    final migration =
        spends.length == 1 &&
        (round == null || round.roundCount == 1) &&
        spends.single.orchardToIronwoodOutput != null;
    final movement = shielding
        ? (ScreenCopy.transparent, ScreenCopy.shieldedOutput)
        : migration
        ? (ScreenCopy.orchard, ScreenCopy.ironwood)
        : null;
    final effect = switch ((voting != null, shielding, migration)) {
      (true, _, _) => const KindChip(
        label: ScreenCopy.votingPower,
        icon: VaultIcons.vote,
      ),
      (_, true, _) => const KindChip(
        label: ScreenCopy.shieldingTransaction,
        icon: VaultIcons.shield,
      ),
      (_, _, true) => const KindChip(
        label: ScreenCopy.youMove,
        icon: VaultIcons.layers,
      ),
      _ => null,
    };
    final centeredReview = singlePayment || paymentCollection || effect != null
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (effect != null) ...[
                Semantics(container: true, child: Align(child: effect)),
                const SizedBox(height: 4),
              ] else if (hasOneTimeInput ||
                  (!publicRecipient && !publicInput && !crossPool)) ...[
                Semantics(
                  container: true,
                  child: Align(
                    child: hasOneTimeInput
                        ? const KindChip(
                            label:
                                '${ScreenCopy.inputs} · ${ScreenCopy.oneTimeAddress}',
                            icon: VaultIcons.experimental,
                            tone: ChipTone.warn,
                          )
                        : const KindChip(
                            label: ScreenCopy.shieldedPayment,
                            icon: VaultIcons.shield,
                          ),
                  ),
                ),
                const SizedBox(height: 4),
              ],
              CurrentReviewActionAmount(
                action: voting != null ? ScreenCopy.votingPower : action,
                amountZat: amountZat,
                centered: true,
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text.rich(
                    TextSpan(
                      text: ScreenCopy.fromPrefix,
                      children: [TextSpan(text: alias)],
                    ),
                    key: const ValueKey('intent-from-alias'),
                    style: text.bodySmall?.copyWith(
                      color: context.secondaryText,
                    ),
                  ),
                  if ((round?.network ?? review!.network) ==
                      SpendNetwork.testnet)
                    Text(
                      ' · ${ScreenCopy.zcashTestnet}',
                      style: text.bodySmall?.copyWith(
                        color: context.secondaryText,
                      ),
                    ),
                  if (isPassphraseWallet && voting == null)
                    const PassphraseWalletBadge(),
                ],
              ),
              if (isPassphraseWallet && voting != null)
                const Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: PassphraseWalletBadge(),
                ),
              if (paymentCollection &&
                  round != null &&
                  round.members.length > 1)
                Text(
                  ScreenCopy.transactionCount(round.members.length),
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(color: context.secondaryText),
                ),
            ],
          )
        : null;
    final individualRecipients = singlePayment
        ? const <_Recipient>[]
        : recipients;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: const ValueKey('verified-value-source'),
          identifier: VaultSemanticIds.reviewSource,
          container: true,
          child: LayoutBuilder(
            builder: (context, bounds) {
              if (centeredReview != null) return centeredReview;
              const markGap = 14.0;
              final badgeBelow =
                  isPassphraseWallet &&
                  PassphraseWalletBadge.naturalWidth(context) >
                      bounds.maxWidth - _IntentMark.diameter - markGap;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _IntentMark(
                        icon: VaultGlyph.wallet,
                        tone: _IntentMarkTone.source,
                      ),
                      const SizedBox(width: markGap),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (round?.isPayment == true &&
                                round!.members.length > 1 &&
                                !round.hasPaymentRecipient) ...[
                              Text(action, style: text.bodySmall),
                              LayoutBuilder(
                                builder: (context, titleBounds) {
                                  final title = ScreenCopy.transactionCount(
                                    round.members.length,
                                  );
                                  final direction = Directionality.of(context);
                                  final scaler = MediaQuery.textScalerOf(
                                    context,
                                  );
                                  final layout = balancedTitleLayout(
                                    title: title,
                                    style: DefaultTextStyle.of(context).style
                                        .merge(VaultType.amount),
                                    scaler: scaler,
                                    direction: direction,
                                    locale: Localizations.maybeLocaleOf(
                                      context,
                                    ),
                                    maxWidth: titleBounds.maxWidth,
                                    bold: MediaQuery.boldTextOf(context),
                                  );
                                  return Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: SizedBox(
                                      width: layout.width,
                                      child: Text(
                                        title,
                                        style: layout.style,
                                        textAlign: TextAlign.start,
                                        textDirection: direction,
                                        textScaler: scaler,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ] else
                              CurrentReviewActionAmount(
                                action: voting != null
                                    ? ScreenCopy.votingPower
                                    : action,
                                amountZat: amountZat,
                                uniformDenomination: true,
                                eyebrowStyle: text.bodySmall?.copyWith(
                                  color: context.secondaryText,
                                  fontSize: 16,
                                  height: 20 / 16,
                                ),
                              ),
                            const SizedBox(height: 2),
                            Wrap(
                              spacing: VaultSpacing.xs,
                              runSpacing: VaultSpacing.xxs,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Wrap(
                                  runSpacing: VaultSpacing.xxs,
                                  children: [
                                    Text.rich(
                                      TextSpan(
                                        text: ScreenCopy.fromPrefix,
                                        children: [
                                          TextSpan(
                                            text: alias,
                                            style: TextStyle(
                                              color: heading,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                      key: const ValueKey('intent-from-alias'),
                                      style: text.bodySmall?.copyWith(
                                        color: context.secondaryText,
                                        fontSize: 16,
                                        height: 20 / 16,
                                      ),
                                    ),
                                    if ((round?.network ?? review!.network) ==
                                        SpendNetwork.testnet)
                                      Text(
                                        ' · ${ScreenCopy.zcashTestnet}',
                                        style: text.bodySmall?.copyWith(
                                          color: context.secondaryText,
                                          fontSize: 16,
                                          height: 20 / 16,
                                        ),
                                      ),
                                  ],
                                ),
                                if (isPassphraseWallet && !badgeBelow)
                                  const PassphraseWalletBadge(),
                              ],
                            ),
                            if (round?.isPayment == true &&
                                round!.members.length > 1 &&
                                round.hasPaymentRecipient)
                              Text(
                                ScreenCopy.transactionCount(
                                  round.members.length,
                                ),
                                style: text.bodyLarge,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (badgeBelow)
                    const Padding(
                      padding: EdgeInsets.only(top: VaultSpacing.xxs),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: PassphraseWalletBadge(),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        ?connectionWarning,
        if (!singlePayment && !paymentCollection && effect == null) ...[
          const SizedBox(height: 6),
          const Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: 40,
              height: 30,
              child: VaultIcon(VaultGlyph.arrowDown, size: 18),
            ),
          ),
        ] else
          const SizedBox(height: 16),
        if (round?.isPayment == true && round!.members.length > 1) ...[
          _RoundPaymentDetails(
            key: ValueKey(round.reviewBinding),
            round: round,
          ),
          const SizedBox(height: VaultSpacing.md),
        ],
        if (recipients.length > 1) ...[
          Row(
            children: [
              const _IntentMark(
                icon: VaultGlyph.people,
                tone: _IntentMarkTone.shielded,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  ScreenCopy.toRecipientCount(recipients.length),
                  style: text.bodyMedium?.copyWith(
                    color: heading,
                    fontSize: 16,
                    height: 21 / 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
        for (final (index, recipient) in individualRecipients.indexed) ...[
          if (index > 0) const SizedBox(height: 16),
          if (cardRecipients)
            VerifiedRecipient(
              output: VerifiedValueOutput(
                ownership: VerifiedOutputOwnership.recipient,
                amountZat: recipient.amountZat!,
                poolLabel: recipient.poolLabel,
                addressKind: recipient.addressKind,
                address: recipient.address,
                ownershipNote: recipient.owned
                    ? ScreenCopy.verifiedThisAccount
                    : null,
                memo: switch (recipient.memo) {
                  final memo? when memo.kind != ReviewMemoKind.empty =>
                    VerifiedMemoFacts(
                      displayText: memo.kind == ReviewMemoKind.arbitrary
                          ? ScreenCopy.memoDataDetails
                          : memo.decodedText ?? ScreenCopy.intentNone,
                      rawHex: memo.hex,
                    ),
                  _ => null,
                },
              ),
              index: index,
              semanticIndex: index,
              count: recipients.length,
              compact: false,
              asCard: true,
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _IntentMark(
                  icon: recipient.public ? VaultGlyph.globe : VaultGlyph.shield,
                  tone: recipient.public
                      ? _IntentMarkTone.transparent
                      : _IntentMarkTone.shielded,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        key: ValueKey('verified-value-output-summary-$index'),
                        identifier: VaultSemanticIds.reviewOutputSummary(index),
                        label: recipient.amountZat == null
                            ? voting != null
                                  ? ScreenCopy.delegationRecipientLabel
                                  : ScreenCopy.intentTo(recipient.type)
                            : ScreenCopy.amountSemantics(
                                recipients.length == 1
                                    ? ScreenCopy.toRecipient
                                    : ScreenCopy.recipientOf(
                                        index + 1,
                                        recipients.length,
                                      ),
                                formatZat(recipient.amountZat!),
                              ),
                        excludeSemantics: true,
                        child: Text(
                          voting != null
                              ? ScreenCopy.delegationRecipientLabel
                              : ScreenCopy.intentTo(recipient.type),
                          style: text.bodySmall?.copyWith(
                            color: context.secondaryText,
                            fontSize: 16,
                            height: 18 / 16,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      VaultIdentifiedSemantics(
                        key: ValueKey('verified-value-output-address-$index'),
                        identifier: VaultSemanticIds.reviewOutputAddress(index),
                        child: VaultChunkedValue(
                          recipient.address,
                          semanticsLabel: ScreenCopy.fullAddress(
                            recipient.address,
                          ),
                          style: VaultType.value.copyWith(
                            fontSize: 15,
                            height: 24 / 15,
                          ),
                        ),
                      ),
                      if (recipient.owned)
                        Text(
                          ScreenCopy.verifiedThisAccount,
                          style: text.bodyLarge,
                        ),
                    ],
                  ),
                ),
              ],
            ),
        ],
        if (recipients.isEmpty)
          Text(
            ScreenCopy.intentTo(ScreenCopy.thisAccount),
            style: text.bodyLarge,
          ),
        SizedBox(height: singlePayment ? 4 : 10),
        if (voting != null)
          const Note(ScreenCopy.noFundsSent, tone: NoteTone.ok)
        else if (recipientPrivacyCaution != null)
          VaultCautionCard(
            text: recipientPrivacyCaution,
            icon: publicRecipient ? VaultGlyph.eye : VaultGlyph.warning,
          )
        else
          Padding(
            padding: EdgeInsets.only(left: singlePayment ? 0 : 54),
            child: Text(
              privacy,
              textAlign: singlePayment ? TextAlign.center : TextAlign.start,
              style: text.bodySmall?.copyWith(
                color: context.secondaryText,
                fontSize: 16,
                height: 18 / 16,
              ),
            ),
          ),
        SizedBox(height: singlePayment ? 8 : 20),
        VaultSurface(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (voting != null) ...[
                _VotingFactRow(
                  label: ScreenCopy.votingRoundLabel,
                  value: voting.roundName,
                ),
                const Divider(),
                _VotingFactRow(
                  label: ScreenCopy.snapshotHeight,
                  value: '${voting.snapshotHeight}',
                ),
              ] else ...[
                if (movement case (final from, final to)) ...[
                  VaultFactRow(
                    label: ScreenCopy.move,
                    valueChild: Semantics(
                      label: '$from ${ScreenCopy.to.toLowerCase()} $to',
                      excludeSemantics: true,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 4,
                        children: [
                          Text(from, style: text.bodyLarge),
                          const VaultIcon(VaultGlyph.arrowRight, size: 16),
                          Text(to, style: text.bodyLarge),
                        ],
                      ),
                    ),
                  ),
                  const Divider(),
                ],
                if (singlePayment) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Semantics(
                          key: const ValueKey(
                            'verified-value-output-summary-0',
                          ),
                          identifier: VaultSemanticIds.reviewOutputSummary(0),
                          label: ScreenCopy.amountSemantics(
                            ScreenCopy.toRecipient,
                            formatZat(recipients.single.amountZat!),
                          ),
                          excludeSemantics: true,
                          child: Text(
                            ScreenCopy.intentTo(recipients.single.type),
                            style: text.bodyLarge,
                          ),
                        ),
                        const SizedBox(height: 8),
                        VaultIdentifiedSemantics(
                          key: const ValueKey(
                            'verified-value-output-address-0',
                          ),
                          identifier: VaultSemanticIds.reviewOutputAddress(0),
                          child: VaultChunkedValue(
                            recipients.single.address,
                            semanticsLabel: ScreenCopy.fullAddress(
                              recipients.single.address,
                            ),
                            style: VaultType.value.copyWith(
                              fontSize: 16,
                              height: 22 / 16,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(),
                ],
                if (!cardRecipients) ...[
                  for (final (index, recipient) in recipients.indexed)
                    IntentSummaryRow(
                      label: recipients.length > 1
                          ? ScreenCopy.intentMemo(index + 1)
                          : ScreenCopy.memo,
                      dense: singlePayment,
                      value: recipient.memo?.kind == ReviewMemoKind.arbitrary
                          ? ScreenCopy.memoDataDetails
                          : recipient.memo?.decodedText ??
                                ScreenCopy.intentNone,
                    ),
                  const Divider(),
                ],
                IntentSummaryRow(
                  label: ScreenCopy.networkFee,
                  amountZat: fee,
                  dense: singlePayment,
                ),
                if (feeAboveStandard) const NetworkFeeWarning(),
                if (singlePayment && change > 0) ...[
                  const Divider(),
                  IntentSummaryRow(
                    label: ScreenCopy.backToYou,
                    amountZat: change,
                    dense: true,
                  ),
                ],
                const Divider(),
                if (noExpiry) ...[
                  IntentSummaryRow(
                    dense: singlePayment,
                    label: ScreenCopy.expiry,
                    value: ScreenCopy.noExpiry,
                  ),
                  const Divider(),
                ],
                VaultIdentifiedSemantics(
                  identifier: VaultSemanticIds.reviewTotalDebit,
                  child: IntentSummaryRow(
                    label: ScreenCopy.intentTotal,
                    amountZat: debit,
                    strong: true,
                    dense: singlePayment,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (changeIndexUnusual)
          const Padding(
            padding: EdgeInsets.only(top: 12, left: 16, right: 16),
            child: ChangeIndexUnusualWarning(),
          ),
        if (voting != null) ...[
          const SizedBox(height: 12),
          Text(
            ScreenCopy.snapshotAndRoundProvenance,
            style: text.bodyLarge?.copyWith(color: context.secondaryText),
          ),
        ],
        SizedBox(height: singlePayment ? 8 : 16),
        VaultSurface(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: VaultDetailsRow(
            label: voting == null
                ? ScreenCopy.transactionDetails
                : ScreenCopy.delegationDetails,
            reviewNavigation: true,
            leading: const VaultIcon(VaultGlyph.list),
            semanticsIdentifier: voting == null
                ? VaultSemanticIds.reviewTransactionDetails
                : VaultSemanticIds.reviewDelegationDetails,
            child: VaultInlineDetails(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (detailsIncludeAccount) ...[
                    VaultFactRow(
                      label: ScreenCopy.accountLabel,
                      value: ModelCopy.account0,
                    ),
                    if (!isPassphraseWallet && !accountName.isDefault)
                      VaultFactRow(
                        label: ScreenCopy.accountNameTitle,
                        value: alias,
                      ),
                  ],
                  detailsContent,
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// Keep the drill-down in the frozen review subtree. Losing the review removes
// its contents immediately without needing to retire a separate modal owner.
class _RoundPaymentDetails extends StatelessWidget {
  const _RoundPaymentDetails({super.key, required this.round});

  final NativeSigningRoundReview round;

  @override
  Widget build(BuildContext context) => VaultSurface(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, member) in round.members.indexed) ...[
          if (index > 0) const Divider(height: 1),
          VaultDisclosureRow(
            key: ValueKey('review-transaction-details-${member.globalOrdinal}'),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ScreenCopy.transactionOf(index + 1, round.members.length)),
                VaultFactRow(
                  label: ScreenCopy.fee,
                  valueChild: VaultAmountText(
                    member.review.review.feeZat,
                    style: VaultType.value.copyWith(
                      color: context.secondaryText,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),
            childrenPadding: const EdgeInsets.only(bottom: 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final output in member.review.review.outputs)
                if (!round.isIntermediateOutput(
                  member.globalOrdinal,
                  output,
                )) ...[
                  IntentSummaryRow(
                    label: output.role == SpendOutputRole.ownedInternal
                        ? ScreenCopy.backToYou
                        : ScreenCopy.intentTo(_addressType(output.addressKind)),
                    amountZat: output.amountZat,
                  ),
                  VaultChunkedValue(
                    output.address,
                    semanticsLabel: ScreenCopy.fullAddress(output.address),
                    style: VaultType.value.copyWith(fontSize: 16),
                  ),
                  if (output.memo case final memo?
                      when memo.kind != ReviewMemoKind.empty)
                    IntentSummaryRow(
                      label: ScreenCopy.memo,
                      value: memo.kind == ReviewMemoKind.arbitrary
                          ? ScreenCopy.memoDataDetails
                          : memo.decodedText ?? ScreenCopy.intentNone,
                    ),
                  const Divider(height: 1),
                ],
              IntentSummaryRow(
                label: ScreenCopy.expiry,
                value: ScreenCopy.expiryValue(
                  member.review.review.expiryHeight,
                ),
              ),
            ],
          ),
        ],
      ],
    ),
  );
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
};

class _Recipient {
  const _Recipient({
    required this.address,
    required this.type,
    this.amountZat,
    this.poolLabel,
    this.addressKind,
    this.public = false,
    this.owned = false,
    this.memo,
  });
  final String address, type;
  final int? amountZat;
  final bool public, owned;
  final ReviewMemo? memo;
  final String? poolLabel;
  final SpendAddressKind? addressKind;
}

enum _IntentMarkTone { source, shielded, transparent }

class _IntentMark extends StatelessWidget {
  const _IntentMark({required this.icon, required this.tone});
  static const diameter = 40.0;
  final VaultGlyph icon;
  final _IntentMarkTone tone;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = switch (tone) {
      _IntentMarkTone.source => Theme.of(context).colorScheme.onSurface,
      _IntentMarkTone.shielded =>
        dark ? AppColors.recipientShieldedDark : AppColors.accent,
      _IntentMarkTone.transparent =>
        dark ? AppColors.cautionInkDark : AppColors.lightWarning,
    };
    return ExcludeSemantics(
      child: Container(
        width: diameter,
        height: diameter,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          shape: BoxShape.circle,
          border: Border.all(
            color: dark ? AppColors.darkRaised : AppColors.lightRaised,
          ),
        ),
        child: VaultIcon(icon, size: 20, color: color),
      ),
    );
  }
}

class _VotingFactRow extends StatelessWidget {
  const _VotingFactRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: VaultRequestFactRow(
        label: label,
        value: value,
        valueFontWeight: FontWeight.w400,
      ),
    ),
  );
}

/// A shared review/response card row with a stable right edge and exact value.
/// The source message row with the existing full-text disclosure boundary.
class ReviewMessageRow extends StatelessWidget {
  const ReviewMessageRow({super.key, required this.value});
  final String value;

  @override
  Widget build(BuildContext context) => reviewMemoDisclosure(
    text: value,
    label: 'Message',
    summaryRow: true,
    style: context.type.body,
    shortContent: DetailRow(
      label: 'Message',
      valueContent: Text(
        memoDirectionalText(value),
        semanticsLabel: value,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.end,
      ),
    ),
  );
}

class IntentSummaryRow extends StatelessWidget {
  const IntentSummaryRow({
    super.key,
    required this.label,
    this.value,
    this.amountZat,
    this.strong = false,
    this.dense = false,
    this.memo = false,
  });
  final String label;
  final String? value;
  final int? amountZat;
  final bool strong, dense, memo;
  @override
  Widget build(BuildContext context) {
    final compact = dense && MediaQuery.textScalerOf(context).scale(16) <= 17;
    final isMemo =
        memo ||
        label == ScreenCopy.memo ||
        label.startsWith('${ScreenCopy.memo} ');
    final row = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: compact
            ? 34
            : strong
            ? 52
            : 48,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: compact ? 6 : 12),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final stacked = VaultFactRow.stacks(context, bounds.maxWidth);
            final labelWidget = Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: strong
                    ? Theme.of(context).colorScheme.onSurface
                    : context.secondaryText,
                fontSize: 16,
                height: 22 / 16,
                fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
              ),
            );
            final valueWidget = amountZat == null
                ? Text(
                    isMemo ? memoDirectionalText(value ?? '') : value ?? '',
                    semanticsLabel: isMemo ? value : null,
                    textDirection: isMemo ? TextDirection.ltr : null,
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(height: 22 / 16),
                  )
                : VaultAmountText(
                    amountZat!,
                    style: VaultType.value.copyWith(fontSize: 14),
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                  );
            return stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      labelWidget,
                      const SizedBox(height: 4),
                      valueWidget,
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: labelWidget),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: Align(
                          alignment: Alignment.topRight,
                          child: valueWidget,
                        ),
                      ),
                    ],
                  );
          },
        ),
      ),
    );
    return isMemo && value != null
        ? reviewMemoDisclosure(
            text: value!,
            label: label,
            summaryRow: true,
            style: DefaultTextStyle.of(context).style
                .copyWith(fontSize: 16, height: 22 / 16),
            shortContent: row,
          )
        : row;
  }
}
