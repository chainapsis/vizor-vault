// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.
enum IOSSigningRoundLimits {
  static let maximumCoarserCycles = 2
  static let maximumCycleFrames = 128
  static let maximumEnvelopeBytes = 131072
  static let maximumFirstOfPair = 64
  static let maximumFrames = 219
  static let maximumMembers = 64
  static let maximumMetadataBytes = 4096
  static let maximumResponseBytes = 131072
  static let maximumResponseSlots = 512
  static let maximumReviewBytes = 262144
  static let maximumSide = 117
  static let repairSlotsPerFragment = 2
  static let requestSourceParts = 256
  static let requestUniqueFragments = 512
  static let responseFragmentBytes = 600
  static let responseUniqueFragments = 512
  static let votingUnitZat = 12500000

  static func supportsPurpose(_ purpose: String) -> Bool {
    ["payment", "voting_delegation", "pq_transparent"].contains(purpose)
  }
}
