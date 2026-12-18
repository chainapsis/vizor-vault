// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.
abstract final class ResponseLimits {
  static const maximumAccountedReviewBytes = 2787347;
  static const maximumActionsPerPool = 128;
  static const maximumBallots = 168000000;
  static const maximumCoarserCycles = 2;
  static const maximumCycleFrames = 128;
  static const maximumEnvelopeBytes = 131072;
  static const maximumFacts = 5120;
  static const maximumFirstOfPair = 64;
  static const maximumFrames = 219;
  static const maximumIntermediates = 64;
  static const maximumMemberJsonBytes = 262144;
  static const maximumMembers = 64;
  static const maximumMetadataBytes = 4096;
  static const maximumMoney = 2100000000000000;
  static const maximumPlaybackFrames = 219;
  static const maximumPqInputs = 16;
  static const maximumPqOutputs = 16;
  static const maximumRequiredSignatures = 64;
  static const maximumResponseSlots = 512;
  static const maximumReviewAddressBytes = 512;
  static const maximumReviewBytes = 524288;
  static const maximumReviewCborBytes = 131072;
  static const maximumReviewItems = 512;
  static const maximumRoundAddressBytes = 128;
  static const maximumRoundNameBytes = 384;
  static const maximumSequenceNumber = 1024;
  static const maximumSide = 117;
  static const maximumSignatures = 817;
  static const maximumSignerPcztBytes = 130843;
  static const maximumTotalActions = 256;
  static const ordinaryResponseBytes = 57570;
  static const ordinaryResponseFrames = 96;
  static const pqResponseBytes = 131072;
  static const pqResponseFrames = 219;
  static const repairSlotsPerFragment = 2;
  static const requestSourceParts = 256;
  static const requestUniqueFragments = 512;
  static const responseFragmentBytes = 600;
  static const responseUniqueFragments = 512;
  static const votingUnitZat = 12500000;

  static (int, int) forReview(Object? purpose) => switch (purpose) {
    'payment' => (ordinaryResponseBytes, ordinaryResponseFrames),
    'voting_delegation' => (ordinaryResponseBytes, ordinaryResponseFrames),
    'pq_transparent' => (pqResponseBytes, pqResponseFrames),
    _ => throw const FormatException(),
  };
}
