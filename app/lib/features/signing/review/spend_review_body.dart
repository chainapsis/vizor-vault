import 'package:material_ui/material_ui.dart';

import '../../wallet/state/account_display_name_controller.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/disclosure_row.dart';
import '../../../core/design/widgets/vault_components.dart';
import 'review_details_components.dart';
import 'review_route.dart';
import 'spend_review_details.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import 'verified_value_flow.dart';

class SigningRoundReviewBody extends StatelessWidget {
  const SigningRoundReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.walletName,
    this.isPassphraseWallet = false,
    this.showSigningAccount = true,
    this.detailsSemanticsIdentifier,
  });
  final NativeSigningRoundReview review;
  final AccountDisplayName accountName;
  final String? walletName;
  final bool isPassphraseWallet;
  final bool showSigningAccount;
  final String? detailsSemanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final accountLabel =
        walletName ??
        (isPassphraseWallet ? ModelCopy.account0 : accountName.signingLabel);
    if (review.voting case final voting?) {
      return _VotingRoundReviewBody(
        review: voting,
        accountLabel: accountLabel,
        isPassphraseWallet: isPassphraseWallet,
        showSigningAccount: showSigningAccount,
      );
    }
    if (review.members.length == 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SpendReviewBody(
            review: review.members.single.review.review,
            accountName: accountName,
            walletName: walletName,
            isPassphraseWallet: isPassphraseWallet,
            showSigningAccount: showSigningAccount,
            detailsSemanticsIdentifier: detailsSemanticsIdentifier,
            changeIndexUnusualOverride: review.changeIndexUnusual,
          ),
          if (review.intermediates.isNotEmpty)
            _RoundDependencies(review: review),
        ],
      );
    }
    final publicSource = review.members.any(
      (m) =>
          m.review.review.transparentInputs.isNotEmpty ||
          m.review.review.internalOutputs.any(
            (o) => o.pool == SpendPool.transparent,
          ),
    );
    final crossPool = review.members.any(
      (m) =>
          m.review.review.poolBalances.where((p) => p.netZat != 0).length > 1,
    );
    var outputOffset = 0;
    final members = <Widget>[];
    for (final (index, member) in review.members.indexed) {
      final spend = member.review.review;
      final outputs = verifiedSpendOutputs(
        spend,
        accountName,
        walletName: walletName,
      );
      final recipients = outputs
          .where(
            (o) =>
                o.ownership == VerifiedOutputOwnership.recipient &&
                o.amountZat > 0,
          )
          .toList();
      members.add(
        ReviewSheetSection(
          key: ValueKey('round-member-${member.globalOrdinal}'),
          title: ScreenCopy.transactionOf(index + 1, review.members.length),
          children: [
            for (final (recipientIndex, output) in recipients.indexed)
              Padding(
                key: ValueKey('round-recipient-$index-$recipientIndex'),
                padding: const EdgeInsets.only(top: VaultSpacing.md),
                child: SpendRecipientSummary(
                  output: output,
                  index: recipientIndex,
                  count: recipients.length,
                  semanticIndex: outputOffset + outputs.indexOf(output),
                  publicSource: publicSource,
                  crossPool: crossPool,
                ),
              ),
            if (member.changeIndexUnusual)
              SpendRetainedSummary(outputs: outputs, changeIndexUnusual: true),
            SpendReviewDetails(
              review: spend,
              outputs: outputs,
              outputIndexOffset: outputOffset,
              isPassphraseWallet: isPassphraseWallet,
              showFeeWarning: false,
              changeIndexUnusualOverride: member.changeIndexUnusual,
            ),
          ],
        ),
      );
      outputOffset += outputs.length;
    }
    // Native aggregate totals already remove dependent intermediate funding.
    // Never sum member inputs or retained intermediate outputs here.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showSigningAccount)
          ..._signingFacts(accountLabel, review.network, isPassphraseWallet),
        if (review.externalOutgoingZat > 0)
          _sheetAmount(
            ScreenCopy.toRecipients,
            review.externalOutgoingZat,
            key: const ValueKey('review-action-amount'),
          ),
        _sheetAmount(ScreenCopy.networkFee, review.feeZat),
        if (review.feeAboveStandard) const NetworkFeeWarning(),
        _sheetAmount(
          ScreenCopy.intentTotal,
          review.totalLeavingZat,
          strong: true,
          identifier: VaultSemanticIds.reviewTotalDebit,
        ),
        ...members,
        if (review.intermediates.isNotEmpty) _RoundDependencies(review: review),
      ],
    );
  }
}

class _RoundDependencies extends StatelessWidget {
  const _RoundDependencies({required this.review});
  final NativeSigningRoundReview review;
  @override
  Widget build(BuildContext context) => ReviewSheetSection(
    title: ScreenCopy.linkedTransactionDetails,
    children: [
      VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.reviewLinkedTransactionDetails,
        child: VaultDisclosureRow(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: const Text(ScreenCopy.linkedOutputsDetail),
          children: [
            for (final item in review.intermediates) ...[
              _sheetText(
                ScreenCopy.fromTransaction(item.parentOrdinal + 1),
                _poolLabel(item.pool),
              ),
              _sheetAmount(
                ScreenCopy.outputOrdinal(item.actionIndex + 1),
                item.valueZat,
              ),
            ],
          ],
        ),
      ),
    ],
  );
}

class _VotingRoundReviewBody extends StatelessWidget {
  const _VotingRoundReviewBody({
    required this.review,
    required this.accountLabel,
    required this.isPassphraseWallet,
    required this.showSigningAccount,
  });
  final NativeVotingRoundContent review;
  final String accountLabel;
  final bool isPassphraseWallet, showSigningAccount;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (showSigningAccount)
        ..._signingFacts(
          accountLabel,
          review.members.first.network,
          isPassphraseWallet,
        ),
      _sheetAmount(
        ScreenCopy.votingPower,
        review.delegatedAmountZat,
        key: const ValueKey('review-action-amount'),
      ),
      _sheetAmount(ScreenCopy.amountBeforeRounding, review.rawAmountZat),
      if (review.members.length > 1)
        for (final (index, member) in review.members.indexed)
          _sheetAmount(
            ScreenCopy.qrPart(index + 1, review.members.length),
            member.delegatedAmountZat,
          ),
      _sheetText(ScreenCopy.votingRoundLabel, review.roundName),
      _sheetText(ScreenCopy.snapshotHeight, review.snapshotHeight.toString()),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          ScreenCopy.snapshotFromWallet,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontSize: 16, height: 19 / 16),
        ),
      ),
      ReviewSheetSection(
        title: ScreenCopy.delegationRecipient,
        children: [
          VaultChunkedValue(
            review.hotkeyAddress,
            semanticsLabel: ScreenCopy.delegationRecipientSemantics(
              review.hotkeyAddress,
            ),
            style: VaultType.value.copyWith(fontSize: 14, height: 22 / 14),
          ),
        ],
      ),
    ],
  );
}

/// Sheet-only read-only facts; this widget owns no review route or approval.
class SpendReviewBody extends StatelessWidget {
  const SpendReviewBody({
    super.key,
    required this.review,
    this.accountName = AccountDisplayName.defaultAccount0,
    this.walletName,
    this.isPassphraseWallet = false,
    this.showValueFlow = true,
    this.showResult = true,
    this.showFee = true,
    this.showDebit = true,
    this.showSigningAccount = true,
    this.actionOverride,
    this.detailsSemanticsIdentifier,
    this.changeIndexUnusualOverride,
  });

  final SpendReview review;
  final AccountDisplayName accountName;
  final String? walletName;
  final bool isPassphraseWallet;
  final bool showValueFlow;
  final bool showResult, showFee, showDebit, showSigningAccount;
  final String? actionOverride;
  final String? detailsSemanticsIdentifier;
  final bool? changeIndexUnusualOverride;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SpendReviewSummary(
          review: review,
          outputs: verifiedSpendOutputs(
            review,
            accountName,
            walletName: walletName,
          ),
          accountLabel:
              walletName ??
              (isPassphraseWallet
                  ? ModelCopy.account0
                  : accountName.signingLabel),
          isPassphraseWallet: isPassphraseWallet,
          outputIndexOffset: 0,
          showSigningAccount: showSigningAccount,
          showFee: showFee,
          showDebit: showDebit,
          changeIndexUnusual:
              changeIndexUnusualOverride ?? review.changeIndexUnusual,
        ),
        SpendReviewDetails(
          review: review,
          outputs: verifiedSpendOutputs(
            review,
            accountName,
            walletName: walletName,
          ),
          isPassphraseWallet: isPassphraseWallet,
          showFeeWarning: !showFee,
          changeIndexUnusualOverride: changeIndexUnusualOverride,
          showChangeIndexWarning: false,
        ),
      ],
    ),
  );
}

List<Widget> _signingFacts(
  String accountLabel,
  SpendNetwork network,
  bool passphrase,
) => [
  Semantics(
    key: const ValueKey('verified-value-source'),
    identifier: VaultSemanticIds.reviewSource,
    container: true,
    child: ReviewSheetSummaryRow(
      label: ScreenCopy.signingWith,
      flexibleValue: true,
      value: ReviewSigningAccountValue(
        accountLabel: accountLabel,
        isPassphraseWallet: passphrase,
      ),
    ),
  ),
  _sheetText(ScreenCopy.networkLabel, _networkLabel(network)),
];

Widget _sheetText(String label, String value) => ReviewSheetSummaryRow(
  label: label,
  value: Builder(
    builder: (context) => Text(
      value,
      textAlign: TextAlign.end,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurface,
        fontSize: 16,
        height: 22 / 16,
      ),
    ),
  ),
);

Widget _sheetAmount(
  String label,
  int amount, {
  Key? key,
  bool strong = false,
  String? identifier,
}) => ReviewSheetSummaryRow(
  key: key,
  label: label,
  strong: strong,
  semanticsIdentifier: identifier,
  value: Builder(
    builder: (context) => VaultAmountText(
      amount,
      key: key == null ? null : const ValueKey('review-headline-number'),
      textAlign: TextAlign.end,
      style: VaultType.value.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
        fontSize: 14,
        height: 22 / 14,
        fontWeight: strong ? FontWeight.w500 : FontWeight.w400,
      ),
    ),
  ),
);

String _poolLabel(SpendPool pool) => switch (pool) {
  SpendPool.transparent => ScreenCopy.transparent,
  SpendPool.sapling => ScreenCopy.sapling,
  SpendPool.orchard => ScreenCopy.orchard,
  SpendPool.ironwood => ScreenCopy.ironwood,
};

String _networkLabel(SpendNetwork network) => switch (network) {
  SpendNetwork.mainnet => ScreenCopy.zcashMainnet,
  SpendNetwork.testnet => ScreenCopy.zcashTestnet,
};

bool isSingleSendDetailsReview(SpendReview review) =>
    review.schemaVersion == 2 &&
    review.scope is SingleSpendScope &&
    review.paymentDestinations.isNotEmpty;

bool isSingleSendRoundDetailsReview(NativeSigningRoundReview review) =>
    review.isPayment &&
    review.roundCount == 1 &&
    review.members.length == 1 &&
    review.intermediates.isEmpty &&
    review.members.single.review.review.scope is SingleSpendScope &&
    review.members.single.review.review.paymentDestinations.isNotEmpty;

List<VerifiedValueOutput> verifiedSpendOutputs(
  SpendReview review,
  AccountDisplayName accountName, {
  String? walletName,
  bool includeZeroValueOutputs = false,
}) {
  final migrationOutput = review.orchardToIronwoodOutput;
  final saplingMove = review.isShieldedSaplingMove;
  final outputs = review.hasSaplingSpends && !includeZeroValueOutputs
      ? review.outputs.where(
          (output) => output.amountZat > 0 || output.memo != null,
        )
      : review.outputs;
  return [
    for (final payment in outputs)
      if (!saplingMove &&
          payment.role != SpendOutputRole.ownedInternal &&
          (!review.hasSaplingSpends || payment.amountZat > 0))
        VerifiedValueOutput(
          ownership: VerifiedOutputOwnership.recipient,
          role: payment.role,
          addressKind: payment.addressKind,
          amountZat: payment.amountZat,
          poolLabel: _poolLabel(payment.pool),
          address: payment.address,
          memo: payment.memo == null
              ? null
              : VerifiedMemoFacts(
                  displayText: payment.memo!.displayText,
                  rawHex: payment.memo!.hex,
                ),
          ownershipNote: payment.role == SpendOutputRole.ownedExternalPayment
              ? ScreenCopy.addressBelongsTo(
                  walletName ?? accountName.signingLabel,
                )
              : null,
        ),
    for (final output in outputs)
      if (saplingMove ||
          output.role == SpendOutputRole.ownedInternal ||
          (review.hasSaplingSpends && output.amountZat == 0))
        VerifiedValueOutput(
          ownership: VerifiedOutputOwnership.retained,
          role: output.role,
          addressKind: output.addressKind,
          isMoveTarget:
              (saplingMove && output.amountZat > 0) ||
              identical(migrationOutput, output),
          amountZat: output.amountZat,
          poolLabel: _poolLabel(output.pool),
          address: output.address,
          memo: output.memo == null
              ? null
              : VerifiedMemoFacts(
                  displayText: output.memo!.displayText,
                  rawHex: output.memo!.hex,
                ),
        ),
  ];
}
