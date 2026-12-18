import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

/// Summarize the whole review once. A linked output is not a final payee.
String? reviewExposure(
  Iterable<SpendReview> spends, {
  NativeSigningRoundReview? round,
}) {
  if (round != null &&
      round.hasCoinFunding &&
      (round.members.length == 1 ||
          round.presentation.action == PaymentAction.texPayment)) {
    final outputs = spends.expand((s) => s.outputs);
    if (outputs.any(
      (o) =>
          o.pool == SpendPool.ironwood &&
          o.role == SpendOutputRole.externalPayment,
    )) {
      return outputs.any((o) => o.pool == SpendPool.transparent)
          ? ScreenCopy.shieldedRecipientPublicOwnOutputDetail
          : ScreenCopy.shieldedRecipientPublicSourceDetail;
    }
    return switch (round.presentation.action) {
      PaymentAction.texPayment => ScreenCopy.texPaymentNote,
      PaymentAction.send => ScreenCopy.quantumSafeFundsPaymentNote,
      PaymentAction.shielding => ScreenCopy.quantumSafeFundsShieldNote,
      PaymentAction.moveOut => ScreenCopy.quantumSafeFundsMoveOutNote,
      PaymentAction.moveIn => ScreenCopy.quantumSafeFundsMoveInNote,
      PaymentAction.move => ScreenCopy.transparentAmountsDetail,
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
