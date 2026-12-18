// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.
enum IOSSigningRoundLimits {
  static let maximumCoarserCycles = 2
  static let maximumCycleFrames = 128
  static let maximumEnvelopeBytes = 131072
  static let maximumFirstOfPair = 64
  static let maximumFrames = 219
  static let maximumMembers = 64
  static let maximumMetadataBytes = 4096
  static let maximumResponseSlots = 512
  static let maximumReviewBytes = 551994
  static let maximumSide = 117
  static let ordinaryResponseBytes = 57570
  static let ordinaryResponseFrames = 96
  static let pqResponseBytes = 131072
  static let pqResponseFrames = 219
  static let repairSlotsPerFragment = 2
  static let requestSourceParts = 256
  static let requestUniqueFragments = 512
  static let responseFragmentBytes = 600
  static let responseUniqueFragments = 512
  static let votingUnitZat = 12500000

  static func forReview(_ purpose: String) -> (bytes: Int, frames: Int)? {
    switch purpose {
    case "payment": return (ordinaryResponseBytes, ordinaryResponseFrames)
    case "voting_delegation": return (ordinaryResponseBytes, ordinaryResponseFrames)
    case "pq_transparent": return (pqResponseBytes, pqResponseFrames)
    default: return nil
    }
  }
}
