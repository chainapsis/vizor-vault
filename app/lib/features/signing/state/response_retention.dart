import '../native/signing_round_client.dart';

/// What a shared request owner keeps after its last presentation.
///
/// Native code decides whether an owner may be retained, replaced or
/// redisplayed. This value records only the Dart view of that decision, so a
/// retained response always carries the review it was published with and an
/// owner without a response can never be redisplayed.
sealed class ResponseRetention {
  const ResponseRetention();

  /// Whether native still holds the logical owner after a presentation.
  bool get holdsOwner;

  /// The review to present again, or null when nothing may be redisplayed.
  SharedRoundReviewReady? get redisplayReview;

  /// A verified signing-round response was published with [review].
  ResponseRetention published(SharedRoundReviewReady review) =>
      RetainedRoundResponse(review);

  /// A new review was admitted for this owner. A previously retained response
  /// is detached from the presentation; the owner itself is unchanged.
  ResponseRetention reviewAdmitted();

  /// Native cleanup reported that it retained this owner.
  ResponseRetention retainedByNative();
}

/// No response or owner is retained.
final class NoRetention extends ResponseRetention {
  const NoRetention();

  @override
  bool get holdsOwner => false;

  @override
  SharedRoundReviewReady? get redisplayReview => null;

  @override
  ResponseRetention reviewAdmitted() => this;

  @override
  ResponseRetention retainedByNative() => const RetainedOwner();
}

/// Native retains the logical owner, but no response may be redisplayed.
///
/// This follows an admitted replacement review or a successor stage that
/// native cancelled while keeping the owner.
final class RetainedOwner extends ResponseRetention {
  const RetainedOwner();

  @override
  bool get holdsOwner => true;

  @override
  SharedRoundReviewReady? get redisplayReview => null;

  @override
  ResponseRetention reviewAdmitted() => this;

  @override
  ResponseRetention retainedByNative() => this;
}

/// Native retains the owner and its verified signing-round response.
final class RetainedRoundResponse extends ResponseRetention {
  const RetainedRoundResponse(this.review);

  /// The review the response was published with; redisplay reuses it.
  final SharedRoundReviewReady review;

  @override
  bool get holdsOwner => true;

  @override
  SharedRoundReviewReady get redisplayReview => review;

  @override
  ResponseRetention reviewAdmitted() => const RetainedOwner();

  @override
  ResponseRetention retainedByNative() => this;
}
