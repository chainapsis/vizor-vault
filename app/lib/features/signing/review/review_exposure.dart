import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

/// Summarize the whole review once. A linked output is not a final payee.
String? reviewExposure(
  Iterable<SpendReview> spends, {
  NativeSigningRoundReview? round,
}) {
  // A native move warning applies to its members too. Recipient counts, on
  // the other hand, describe the whole batch and must stay off a single row.
  final singleMember =
      round != null &&
      round.isPayment &&
      round.members.length > 1 &&
      spends.length == 1;
  if (round != null &&
      round.hasCoinFunding &&
      !(singleMember && round.presentation.publicRecipientCount != null)) {
    return switch (round.presentation.coinWarning!) {
      CoinWarning.shieldedRecipientPublicReturn =>
        ScreenCopy.shieldedRecipientPublicOwnOutputDetail,
      CoinWarning.shieldedRecipient =>
        ScreenCopy.shieldedRecipientPublicSourceDetail,
      CoinWarning.texPayment => ScreenCopy.texPaymentNote,
      CoinWarning.payment => ScreenCopy.postQuantumFundsPaymentNote,
      CoinWarning.batchPayment ||
      CoinWarning.batchPaymentCrossPool => ScreenCopy.reviewDisclosure(
        publicCount: round.presentation.publicRecipientCount!,
        multipleRecipients: round.presentation.recipientCount > 1,
        transparentFunds: round.hasCoinFunding,
        movesBetweenPools:
            round.presentation.coinWarning == CoinWarning.batchPaymentCrossPool,
      ),
      CoinWarning.shielding => ScreenCopy.postQuantumFundsShieldNote,
      CoinWarning.moveOut => ScreenCopy.postQuantumFundsMoveOutNote,
      CoinWarning.moveIn => ScreenCopy.postQuantumFundsMoveInNote,
      CoinWarning.move => ScreenCopy.transparentAmountsDetail,
    };
  }
  if ((round == null || singleMember) &&
      spends.length == 1 &&
      spends.single.isCoinFundedV7) {
    final spend = spends.single;
    final postQuantum = spend.quantumSafeInputs.isNotEmpty;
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
    if (external.isNotEmpty &&
        external.every((o) => o.pool == SpendPool.transparent)) {
      return ScreenCopy.postQuantumFundsPaymentNote;
    }
    if (external.isEmpty) {
      if (!postQuantum && claimedOwn) {
        return ScreenCopy.postQuantumFundsMoveInNote;
      }
      if (postQuantum && !claimedOwn && publicOutput) {
        return ScreenCopy.postQuantumFundsMoveOutNote;
      }
      return spend.shieldedValueIncreaseZat > 0
          ? ScreenCopy.postQuantumFundsShieldNote
          : ScreenCopy.transparentAmountsDetail;
    }
    if (!claimedOwn && external.every((o) => o.pool != SpendPool.transparent)) {
      return publicOutput
          ? ScreenCopy.shieldedRecipientPublicOwnOutputDetail
          : ScreenCopy.shieldedRecipientPublicSourceDetail;
    }
    // Mixed public and shielded recipients still need the counts below.
  }
  final recipients = round == null || singleMember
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
