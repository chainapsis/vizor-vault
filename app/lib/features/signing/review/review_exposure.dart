import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

String quantumExposure(PqReviewAction action) => switch (action) {
  PqReviewAction.send => ScreenCopy.quantumStoragePaymentNote,
  PqReviewAction.shielding => ScreenCopy.quantumStorageShieldNote,
  PqReviewAction.moveOut => ScreenCopy.quantumStorageMoveOutNote,
  PqReviewAction.moveIn => ScreenCopy.quantumStorageMoveInNote,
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
  // A Sapling to Ironwood move already names its public amount. Keep
  // other transfers in this member or elsewhere in the batch visible.
  final otherPoolTransfers = spends.any((spend) {
    final pools = spend.poolBalances.where((balance) => balance.netZat != 0);
    return pools.length > (spend.movesSaplingToIronwood ? 2 : 1);
  });
  return ScreenCopy.reviewDisclosure(
    publicCount: publicCount,
    multipleRecipients: recipientCount > 1,
    transparentFunds: spends.any(
      (s) =>
          s.transparentInputs.isNotEmpty ||
          s.internalOutputs.any((o) => o.pool == SpendPool.transparent),
    ),
    saplingToIronwood: spends.any((s) => s.movesSaplingToIronwood),
    otherPoolTransfers: otherPoolTransfers,
  );
}
