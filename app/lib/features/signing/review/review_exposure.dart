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
  // A batch drill-down has no per-member warning from native. Classify
  // only that transaction, never the aggregate batch or its other members.
  if (round == null && spends.length == 1 && spends.single.isCoinFundedV7) {
    final spend = spends.single;
    final quantumSafe = spend.quantumSafeInputs.isNotEmpty;
    final destinations = spend.paymentDestinations;
    final external = destinations.where(
      (o) => o.role == SpendOutputRole.externalPayment,
    );
    final claimedOwn = destinations.any(
      (o) => o.role == SpendOutputRole.claimedOwnPayment,
    );
    final publicOutput = spend.outputs.any(
      (o) => o.pool == SpendPool.transparent,
    );
    if (external.isEmpty) {
      if (!quantumSafe && claimedOwn) {
        return ScreenCopy.quantumSafeFundsMoveInNote;
      }
      if (!claimedOwn && (quantumSafe || destinations.isEmpty)) {
        if (quantumSafe && publicOutput) {
          return ScreenCopy.quantumSafeFundsMoveOutNote;
        }
        return spend.shieldedValueIncreaseZat > 0
            ? ScreenCopy.quantumSafeFundsShieldNote
            : ScreenCopy.transparentAmountsDetail;
      }
    }
    if (external.every((o) => o.pool == SpendPool.transparent)) {
      return ScreenCopy.quantumSafeFundsPaymentNote;
    }
    if (!claimedOwn && external.every((o) => o.pool != SpendPool.transparent)) {
      return publicOutput
          ? ScreenCopy.shieldedRecipientPublicOwnOutputDetail
          : ScreenCopy.shieldedRecipientPublicSourceDetail;
    }
    // Mixed public and shielded recipients still need the counts below.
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
