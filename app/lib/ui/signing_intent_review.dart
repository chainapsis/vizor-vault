import 'package:material_ui/material_ui.dart';

import '../data/account_display_name.dart';
import '../data/native_signing_round_review.dart';
import '../data/review.dart';
import '../data/review_memo.dart';
import '../data/spend_review.dart';
import 'app_theme.dart';
import 'balanced_title.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'vault_components.dart';
import 'passphrase_wallet_badge.dart';
import 'review_route.dart';
import 'review_presentation.dart' show memoDirectionalText;
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';
import 'verified_value_flow.dart';
import 'vault_icon.dart';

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
    this.batchReview,
    this.review,
    this.detailsIncludeAccount = true,
    this.isPassphraseWallet = false,
  });
  final int amountZat;
  final String action;
  final AccountDisplayName accountName;
  final NativeSigningRoundReview? roundReview;
  final IndependentBatchReview? batchReview;
  final SpendReview? review;
  final Widget detailsContent;
  final bool detailsIncludeAccount;
  final bool isPassphraseWallet;

  @override
  Widget build(BuildContext context) {
    final round = roundReview;
    final batch = batchReview;
    final voting = round?.voting;
    final spends = <SpendReview>[
      ?review,
      if (round?.isPayment == true)
        for (final member in round!.members) member.review.review,
    ];
    final outputs = <SpendOutput>[
      if (round?.isPayment == true)
        for (final member in round!.members)
          for (final output in member.review.review.payments)
            if (!round.intermediates.any(
              (link) =>
                  link.parentOrdinal == member.globalOrdinal &&
                  link.pool == output.pool &&
                  link.actionIndex == output.actionIndex,
            ))
              output,
      if (review != null) ...review!.payments,
    ];
    // Exclude only intermediates identified by the frozen native round. Final
    // owned destinations stay visible; dependencies remain in the details.
    if (outputs.isEmpty && round?.isPayment == true) {
      for (final member in round!.members) {
        outputs.addAll(
          member.review.review.internalOutputs.where(
            (output) => !round.intermediates.any(
              (link) =>
                  link.parentOrdinal == member.globalOrdinal &&
                  link.pool == output.pool &&
                  link.actionIndex == output.actionIndex,
            ),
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
      if (batch != null)
        for (final item in batch.items)
          _Recipient(
            address: item.external['address'] as String,
            poolLabel: _poolLabel(item.pool),
            memoHex: item.memoHex,
            type: item.pool == SpendPool.transparent
                ? ScreenCopy.transparentAddress
                : ScreenCopy.unifiedAddress,
            amountZat: item.recipientZat,
            public: item.pool == SpendPool.transparent,
            memoText: item.memoText,
            hasMemoData: item.external['memo_kind'] == 'arbitrary',
          ),
      if (voting != null)
        _Recipient(
          address: voting.hotkeyAddress,
          type: ScreenCopy.votingAuthority,
        ),
    ];
    final cardRecipients =
        batch != null ||
        recipients.length > 1 ||
        (round?.isPayment == true && round!.members.length > 1);
    final fee = voting != null
        ? null
        : batch?.totalFeeZat ??
              (round?.isPayment == true ? round!.feeZat : review!.feeZat);
    final feeAboveStandard =
        voting == null &&
        (batch?.feeAboveStandard ??
            (round?.isPayment == true
                ? round!.feeAboveStandard
                : review!.feeAboveStandard));
    final changeIndexUnusual =
        voting == null &&
        (round?.isPayment == true
            ? round!.changeIndexUnusual
            : review?.changeIndexUnusual ?? false);
    final noExpiry =
        voting == null &&
        (spends.any((spend) => spend.expiryHeight == 0) ||
            (batch?.items.any((item) => item.expiryHeight == 0) ?? false));
    final debit = voting != null
        ? null
        : batch?.totalDebitZat ??
              (round?.isPayment == true
                  ? round!.totalLeavingZat
                  : review!.externalDebitZat);
    final publicRecipient = recipients.any((recipient) => recipient.public);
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
        batch == null &&
        voting == null &&
        ((round?.isPayment == true &&
                round!.members.every(
                  (member) => member.review.review.payments.every(
                    (output) => output.role != SpendOutputRole.externalPayment,
                  ),
                )) ||
            (review != null &&
                review!.payments.every(
                  (output) => output.role != SpendOutputRole.externalPayment,
                )));
    final privacy = voting != null
        ? ScreenCopy.noFundsSent
        : publicRecipient
        ? ScreenCopy.publicRecipientCaution
        : internalOnly
        ? action == ScreenCopy.youMove
              ? ScreenCopy.movedWithinWallet
              : publicInput
              ? ScreenCopy.retainedPublicInputPrivacy
              : crossPool
              ? ScreenCopy.retainedCrossPoolPrivacy
              : ScreenCopy.staysInWallet
        : publicInput
        ? ScreenCopy.publicInputPrivacy
        : crossPool
        ? ScreenCopy.crossPoolPrivacy
        : batch != null
        ? ScreenCopy.checkedPayment
        : recipients.isNotEmpty &&
              recipients.every((recipient) => recipient.owned)
        ? ScreenCopy.staysInWallet
        : ScreenCopy.privateIntent;
    final alias = isPassphraseWallet
        ? ModelCopy.account0
        : accountName.customLabel ?? ModelCopy.account0;
    final text = Theme.of(context).textTheme;
    final heading = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: const ValueKey('verified-value-source'),
          identifier: VaultSemanticIds.reviewSource,
          container: true,
          child: LayoutBuilder(
            builder: (context, bounds) {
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
                                !round.hasExternalPayment) ...[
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
                              ReviewActionAmount(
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
                                    if ((round?.network ??
                                            batch?.network ??
                                            review!.network) ==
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
                            if (batch != null ||
                                (round?.isPayment == true &&
                                    round!.members.length > 1 &&
                                    round.hasExternalPayment))
                              Text(
                                ScreenCopy.transactionCount(
                                  batch?.items.length ?? round!.members.length,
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
        if (batch == null) ...[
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
        if (recipients.length > 1 && batch == null) ...[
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
        for (final (index, recipient) in recipients.indexed) ...[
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
                memo:
                    (recipient.memo == null &&
                            recipient.memoText == null &&
                            !recipient.hasMemoData) ||
                        recipient.memo?.kind == ReviewMemoKind.empty
                    ? null
                    : VerifiedMemoFacts(
                        displayText:
                            recipient.hasMemoData ||
                                recipient.memo?.kind == ReviewMemoKind.arbitrary
                            ? ScreenCopy.memoDataDetails
                            : recipient.memo?.decodedText ??
                                  recipient.memoText ??
                                  ScreenCopy.intentNone,
                        rawHex: recipient.memo?.hex ?? recipient.memoHex!,
                      ),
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
        const SizedBox(height: 10),
        if (voting != null)
          Semantics(
            container: true,
            child: VaultSurface(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VaultIcon(VaultGlyph.info, size: 20, color: heading),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      ScreenCopy.noFundsSent,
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
            ),
          )
        else if (publicRecipient)
          VaultCautionCard(text: privacy, icon: VaultGlyph.eye)
        else
          Padding(
            padding: const EdgeInsets.only(left: 54),
            child: Text(
              privacy,
              style: text.bodySmall?.copyWith(
                color: context.secondaryText,
                fontSize: 16,
                height: 18 / 16,
              ),
            ),
          ),
        const SizedBox(height: 20),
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
                if (!cardRecipients) ...[
                  for (final (index, recipient) in recipients.indexed)
                    IntentSummaryRow(
                      label: recipients.length > 1
                          ? ScreenCopy.intentMemo(index + 1)
                          : ScreenCopy.memo,
                      value:
                          recipient.hasMemoData ||
                              recipient.memo?.kind == ReviewMemoKind.arbitrary
                          ? ScreenCopy.memoDataDetails
                          : recipient.memo?.decodedText ??
                                recipient.memoText ??
                                ScreenCopy.intentNone,
                    ),
                  const Divider(),
                ],
                IntentSummaryRow(label: ScreenCopy.networkFee, amountZat: fee),
                if (feeAboveStandard) const NetworkFeeWarning(),
                const Divider(),
                if (noExpiry) ...[
                  const IntentSummaryRow(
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
        const SizedBox(height: 16),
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
                  if (batch == null && detailsIncludeAccount) ...[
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
    this.memoHex,
    this.public = false,
    this.owned = false,
    this.memo,
    this.memoText,
    this.hasMemoData = false,
  });
  final String address, type;
  final int? amountZat;
  final bool public, owned, hasMemoData;
  final ReviewMemo? memo;
  final String? memoText, poolLabel, memoHex;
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
class IntentSummaryRow extends StatelessWidget {
  const IntentSummaryRow({
    super.key,
    required this.label,
    this.value,
    this.amountZat,
    this.strong = false,
  });
  final String label;
  final String? value;
  final int? amountZat;
  final bool strong;
  @override
  Widget build(BuildContext context) {
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: strong ? 52 : 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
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
                    label == ScreenCopy.memo ||
                            label.startsWith('${ScreenCopy.memo} ')
                        ? memoDirectionalText(value ?? '')
                        : value ?? '',
                    semanticsLabel:
                        label == ScreenCopy.memo ||
                            label.startsWith('${ScreenCopy.memo} ')
                        ? value
                        : null,
                    textDirection:
                        label == ScreenCopy.memo ||
                            label.startsWith('${ScreenCopy.memo} ')
                        ? TextDirection.ltr
                        : null,
                    textAlign: stacked ? TextAlign.start : TextAlign.end,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      height: 22 / 16,
                    ),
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
    final isMemo =
        label == ScreenCopy.memo || label.startsWith('${ScreenCopy.memo} ');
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
