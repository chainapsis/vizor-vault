import '../../../core/copy/screen_copy.dart';
import '../../../core/review/native_signing_round_review.dart';
import '../../../core/review/spend_review.dart';

String quantumExposure(PqReviewAction action) => switch (action) {
  PqReviewAction.send => ScreenCopy.quantumStoragePaymentNote,
  PqReviewAction.shielding => ScreenCopy.quantumStorageShieldNote,
  PqReviewAction.moveOut => ScreenCopy.quantumStorageMoveOutNote,
  PqReviewAction.moveIn => ScreenCopy.quantumStorageMoveInNote,
};

/// Independent disclosures. A public payee does not hide a public input or
/// pool transition. Never count a dependency as a final recipient.
List<String> reviewExposures(
  Iterable<SpendReview> spends, {
  NativeSigningRoundReview? round,
  bool response = false,
  bool shielding = false,
}) {
  final publicCount = round == null
      ? spends
            .expand((s) => s.paymentDestinations)
            .where((o) => o.pool == SpendPool.transparent)
            .length
      : round.members.fold<int>(
          0,
          (sum, m) =>
              sum +
              m.review.review.paymentDestinations
                  .where(
                    (o) =>
                        o.pool == SpendPool.transparent &&
                        !round.isIntermediateOutput(m.ordinal, o),
                  )
                  .length,
        );
  final source = spends.any(
    (s) =>
        s.transparentInputs.isNotEmpty ||
        s.internalOutputs.any((o) => o.pool == SpendPool.transparent),
  );
  final cross = spends.any(
    (s) => s.poolBalances.where((p) => p.netZat != 0).length > 1,
  );
  final sapling = spends.any((s) => s.movesSaplingToIronwood);
  final owned = round != null
      ? !round.hasExternalPayment
      : spends.every(
          (s) => s.paymentDestinations.every(
            (o) => o.role != SpendOutputRole.externalPayment,
          ),
        );
  final shield =
      shielding || (response && (round?.allMembersShielding ?? false));
  // Only collapse the two statements when they describe the same flow.
  final compactSapling =
      response &&
      sapling &&
      cross &&
      spends.length == 1 &&
      spends.single.poolBalances
          .where((p) => p.netZat != 0)
          .every(
            (p) => p.pool == SpendPool.sapling || p.pool == SpendPool.ironwood,
          );
  return [
    ?ScreenCopy.recipientPrivacyCaution(
      publicCount,
      movesSaplingToIronwood: sapling && !compactSapling,
    ),
    if (source)
      shield
          ? ScreenCopy.shieldingPublicSourceDetail
          : publicCount > 0
          ? 'Transparent amounts are public.'
          : owned
          ? ScreenCopy.retainedPublicInputPrivacy
          : ScreenCopy.publicInputPrivacy,
    if (compactSapling)
      "Sapling outflow is public."
    else if (cross)
      publicCount > 0 || source || sapling
          ? 'Cross-pool amounts are public.'
          : owned
          ? ScreenCopy.retainedCrossPoolPrivacy
          : ScreenCopy.crossPoolPrivacy,
    if (round?.disclosesSaplingViewing ?? spends.any((s) => s.hasSaplingSpends))
      response ? ScreenCopy.saplingResponseViewingWarning : "Anyone who scans the signed response can see this vault's Sapling activity.",
  ];
}

List<String> responseExposures(NativeSigningRoundReview round) {
  final pq = round.pqTransparent;
  if (pq != null) return [quantumExposure(pq.action)];
  if (!round.isPayment) return const [];
  return reviewExposures(
    round.members.map((m) => m.review.review),
    round: round,
    response: true,
  );
}
