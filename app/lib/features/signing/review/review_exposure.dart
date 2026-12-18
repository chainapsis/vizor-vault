import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

/// Summarize the whole review once. A linked output is not a final payee.
String? reviewExposure(
  Iterable<SpendReview> spends, {
  NativeSigningRoundReview? round,
}) {
  if (round != null && round.hasCoinFunding) {
    return switch (round.presentation.coinWarning!) {
      CoinWarning.shieldedRecipientPublicReturn =>
        ScreenCopy.shieldedRecipientPublicOwnOutputDetail,
      CoinWarning.shieldedRecipient =>
        ScreenCopy.shieldedRecipientPublicSourceDetail,
      CoinWarning.mixedRecipients =>
        ScreenCopy.quantumSafeFundsMixedRecipientsNote,
      CoinWarning.texPayment => ScreenCopy.texPaymentNote,
      CoinWarning.payment => ScreenCopy.quantumSafeFundsPaymentNote,
      CoinWarning.batchPayment ||
      CoinWarning.batchPaymentCrossPool => ScreenCopy.reviewDisclosure(
        publicCount: round.presentation.publicRecipientCount!,
        multipleRecipients: round.presentation.recipientCount > 1,
        transparentFunds: round.hasCoinFunding,
        movesBetweenPools:
            round.presentation.coinWarning == CoinWarning.batchPaymentCrossPool,
      ),
      CoinWarning.shielding => ScreenCopy.quantumSafeFundsShieldNote,
      CoinWarning.moveOut => ScreenCopy.quantumSafeFundsMoveOutNote,
      CoinWarning.moveIn => ScreenCopy.quantumSafeFundsMoveInNote,
      CoinWarning.move => ScreenCopy.transparentAmountsDetail,
    };
  }
  final recipients = round == null
      ? spends.expand((s) => s.paymentDestinations)
      : round.members.expand(
          (member) => member.review.review.paymentDestinations.where(
            (output) => !round.isIntermediateOutput(member.ordinal, output),
          ),
        );
  var publicCount = 0;
  var recipientCount = 0;
  for (final output in recipients) {
    recipientCount++;
    if (output.pool == SpendPool.transparent) publicCount++;
  }
  return ScreenCopy.reviewDisclosure(
    publicCount: publicCount,
    multipleRecipients: recipientCount > 1,
    transparentFunds: spends.any(
      (s) =>
          s.quantumSafeInputs.isNotEmpty ||
          s.transparentInputs.isNotEmpty ||
          s.internalOutputs.any((o) => o.pool == SpendPool.transparent),
    ),
    movesBetweenPools: spends.any((spend) => spend.movesBetweenPools),
  );
}
