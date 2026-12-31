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
      CoinWarning.payment => ScreenCopy.postQuantumFundsPaymentNote,
      CoinWarning.batchPayment ||
      CoinWarning.batchPaymentCrossPool => _batchDisclosure(round),
      CoinWarning.shielding => ScreenCopy.postQuantumFundsShieldNote,
      CoinWarning.moveOut => ScreenCopy.postQuantumFundsMoveOutNote,
      CoinWarning.moveIn => ScreenCopy.postQuantumFundsMoveInNote,
      CoinWarning.move => ScreenCopy.transparentAmountsDetail,
    };
  }
  // A batch drill-down has no per-member warning from native. Classify
  // only that transaction, never the aggregate batch or its other members.
  if (round == null && spends.length == 1 && spends.single.isCoinFundedV7) {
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
    if (external.isEmpty) {
      if (!postQuantum && claimedOwn) {
        return ScreenCopy.postQuantumFundsMoveInNote;
      }
      if (!claimedOwn && (postQuantum || destinations.isEmpty)) {
        if (postQuantum && publicOutput) {
          return ScreenCopy.postQuantumFundsMoveOutNote;
        }
        return spend.shieldedValueIncreaseZat > 0
            ? ScreenCopy.postQuantumFundsShieldNote
            : ScreenCopy.transparentAmountsDetail;
      }
    }
    if (external.every((o) => o.pool == SpendPool.transparent)) {
      return ScreenCopy.postQuantumFundsPaymentNote;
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
  var hasClaimedOwn = false;
  for (final output in recipients) {
    if (output.role == SpendOutputRole.claimedOwnPayment) {
      hasClaimedOwn = true;
      continue;
    }
    recipientCount++;
    if (output.pool == SpendPool.transparent) publicCount++;
  }
  return ScreenCopy.reviewDisclosure(
    publicCount: publicCount,
    recipientCount: recipientCount,
    transparentFunds:
        hasClaimedOwn ||
        spends.any(
          (s) =>
              s.quantumSafeInputs.isNotEmpty ||
              s.transparentInputs.isNotEmpty ||
              s.internalOutputs.any((o) => o.pool == SpendPool.transparent),
        ),
    movesBetweenPools: spends.any((spend) => spend.movesBetweenPools),
  );
}

// Native payment totals include claimed post-quantum outputs until signing
// verifies ownership. They are public outputs, but not other recipients.
String? _batchDisclosure(NativeSigningRoundReview round) {
  final presentation = round.presentation;
  final claimedOwn = round.members
      .expand(
        (member) => member.review.review.paymentDestinations.where(
          (output) =>
              output.role == SpendOutputRole.claimedOwnPayment &&
              !round.isIntermediateOutput(member.ordinal, output),
        ),
      )
      .length;
  return ScreenCopy.reviewDisclosure(
    publicCount: presentation.publicRecipientCount! - claimedOwn,
    recipientCount: presentation.recipientCount - claimedOwn,
    transparentFunds: true,
    movesBetweenPools:
        presentation.coinWarning == CoinWarning.batchPaymentCrossPool,
  );
}
