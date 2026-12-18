part of 'signing_intent_review.dart';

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
            key: ValueKey('review-transaction-details-${member.ordinal}'),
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
                if (!round.isIntermediateOutput(member.ordinal, output)) ...[
                  IntentSummaryRow(
                    label: !output.role.paysRecipient
                        ? ScreenCopy.backToYou
                        : output.role == SpendOutputRole.claimedOwnPayment
                        ? ScreenCopy.toOwnAddress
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
