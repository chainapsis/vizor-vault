import '../../../core/review/spend_review.dart';

/// Selects compact presentation only from complete, native-verified ownership.
/// This does not admit a request or change any approval-bound facts.
bool reviewProvesOwnedDestinations(Iterable<SpendReview> reviews) {
  final spends = reviews.toList();
  return spends.isNotEmpty &&
      spends.every(
        (review) =>
            review.outputs.isNotEmpty &&
            review.opaqueZeroOutputs.isEmpty &&
            review.outputs.every(
              (output) =>
                  output.role == SpendOutputRole.ownedInternal ||
                  output.role == SpendOutputRole.ownedExternalPayment,
            ),
      );
}
