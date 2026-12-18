import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

String quantumExposure(NativePqTransparentContent review) {
  if (review.outputs.any(
    (o) => o.kind == NativePqTransparentOutputKind.shieldedPayment,
  )) {
    // Only another wallet's output is a recipient. Beside a shielded external
    // payment, a public output can only be this vault's own: still public on
    // chain, so it is disclosed, but not as a recipient.
    final publicCount = review.outputs
        .where((o) => o.role == PqOutputRole.recipient && !o.isShielded)
        .length;
    if (publicCount == 0) {
      return review.outputs.any((o) => !o.isShielded)
          ? ScreenCopy.shieldedRecipientPublicOwnOutputDetail
          : ScreenCopy.shieldedRecipientPublicSourceDetail;
    }
    return ScreenCopy.reviewDisclosure(
      publicCount: publicCount,
      multipleRecipients: true,
      transparentFunds: true,
      movesBetweenPools: true,
    )!;
  }
  return switch (review.action) {
    PqReviewAction.texPayment => ScreenCopy.texPaymentNote,
    PqReviewAction.send => ScreenCopy.quantumSafeFundsPaymentNote,
    PqReviewAction.shielding => ScreenCopy.quantumSafeFundsShieldNote,
    PqReviewAction.moveOut => ScreenCopy.quantumSafeFundsMoveOutNote,
    PqReviewAction.moveIn => ScreenCopy.quantumSafeFundsMoveInNote,
  };
}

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
