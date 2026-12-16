// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.
enum IOSSigningRoundLimits {
  static let compactResponseFrames = 40
  static let compactResponseUniqueFragments = 256
  static let maximumAccountedReviewBytes = 2787347
  static let maximumActionsPerPool = 64
  static let maximumBallots = 168000000
  static let maximumCoarserCycles = 2
  static let maximumCycleFrames = 128
  static let maximumEnvelopeBytes = 131072
  static let maximumFacts = 5120
  static let maximumFirstOfPair = 64
  static let maximumFrames = 219
  static let maximumIntermediates = 64
  static let maximumMemberJsonBytes = 131072
  static let maximumMembers = 40
  static let maximumMetadataBytes = 4096
  static let maximumMoney = 2100000000000000
  static let maximumPlaybackFrames = 219
  static let maximumPqInputs = 16
  static let maximumPqOutputs = 16
  static let maximumRequiredSignatures = 64
  static let maximumResponseSlots = 512
  static let maximumReviewAddressBytes = 512
  static let maximumReviewBytes = 262144
  static let maximumReviewCborBytes = 65536
  static let maximumReviewItems = 128
  static let maximumRoundAddressBytes = 128
  static let maximumRoundNameBytes = 384
  static let maximumSequenceNumber = 1024
  static let maximumSide = 117
  static let maximumSignatures = 96
  static let maximumSignerPcztBytes = 65536
  static let maximumTotalActions = 128
  static let ordinaryResponseBytes = 12800
  static let ordinaryResponseFrames = 32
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
