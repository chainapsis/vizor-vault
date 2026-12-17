import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

String quantumExposure(PqReviewAction action) => switch (action) {
  PqReviewAction.texFunding => ScreenCopy.texFundingNote,
  PqReviewAction.texPayment => ScreenCopy.texPaymentNote,
  PqReviewAction.send => ScreenCopy.quantumSafeFundsPaymentNote,
  PqReviewAction.shielding => ScreenCopy.quantumSafeFundsShieldNote,
  PqReviewAction.moveOut => ScreenCopy.quantumSafeFundsMoveOutNote,
  PqReviewAction.moveIn => ScreenCopy.quantumSafeFundsMoveInNote,
};

/// Summarize the whole review once. A linked output is not a final payee.
String? reviewExposure(
  Iterable<SpendReview> spends, {
  NativeSigningRoundReview? round,
}) {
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
          s.transparentInputs.isNotEmpty ||
          s.internalOutputs.any((o) => o.pool == SpendPool.transparent),
    ),
    movesBetweenPools: spends.any((spend) => spend.movesBetweenPools),
  );
}
