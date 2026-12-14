/// A bounded review-decoding reason. It contains no request or wallet data.
enum ReviewProjectionFailureReason { memberSchema, aggregateFeeFlag }

final class ReviewProjectionFailure extends FormatException {
  const ReviewProjectionFailure(this.reason)
    : super('Invalid native review projection');

  final ReviewProjectionFailureReason reason;
}
