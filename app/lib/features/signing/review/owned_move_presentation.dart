import '../../../core/review/spend_review.dart';

/// Opaque zero outputs do not change the role of decoded destinations.
bool decodedDestinationsAreOwned(Iterable<SpendReview> reviews) =>
    reviews.isNotEmpty &&
    reviews.every(
      (review) =>
          review.outputs.isNotEmpty &&
          review.outputs.every(
            (output) =>
                output.role == SpendOutputRole.ownedInternal ||
                output.role == SpendOutputRole.ownedExternalPayment,
          ),
    );

/// Selects compact presentation only from complete, native-verified ownership.
/// Keep the full review whenever any output is opaque.
bool reviewProvesOwnedDestinations(Iterable<SpendReview> reviews) =>
    decodedDestinationsAreOwned(reviews) &&
    reviews.every((review) => review.opaqueZeroOutputs.isEmpty);
