// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.
package com.keplr.vizor.vault

object ResponseLimits {
    const val compactResponseFrames = 40
    const val compactResponseUniqueFragments = 256
    const val maximumAccountedReviewBytes = 2787347
    const val maximumActionsPerPool = 64
    const val maximumBallots = 168000000
    const val maximumCoarserCycles = 2
    const val maximumCycleFrames = 128
    const val maximumEnvelopeBytes = 131072
    const val maximumFacts = 5120
    const val maximumFirstOfPair = 64
    const val maximumFrames = 219
    const val maximumIntermediates = 64
    const val maximumMemberJsonBytes = 131072
    const val maximumMembers = 40
    const val maximumMetadataBytes = 4096
    const val maximumMoney = 2100000000000000
    const val maximumPlaybackFrames = 219
    const val maximumPqInputs = 16
    const val maximumPqOutputs = 16
    const val maximumRequiredSignatures = 64
    const val maximumResponseSlots = 512
    const val maximumReviewAddressBytes = 512
    const val maximumReviewBytes = 262144
    const val maximumReviewCborBytes = 65536
    const val maximumReviewItems = 128
    const val maximumRoundAddressBytes = 128
    const val maximumRoundNameBytes = 384
    const val maximumSequenceNumber = 1024
    const val maximumSide = 117
    const val maximumSignatures = 96
    const val maximumSignerPcztBytes = 65536
    const val maximumTotalActions = 128
    const val ordinaryResponseBytes = 12800
    const val ordinaryResponseFrames = 32
    const val pqResponseBytes = 131072
    const val pqResponseFrames = 219
    const val repairSlotsPerFragment = 2
    const val requestSourceParts = 256
    const val requestUniqueFragments = 512
    const val responseFragmentBytes = 600
    const val responseUniqueFragments = 512
    const val votingUnitZat = 12500000

    internal fun forReview(purpose: String?): Pair<Long, Long>? = when (purpose) {
        "payment" -> ordinaryResponseBytes.toLong() to ordinaryResponseFrames.toLong()
        "voting_delegation" -> ordinaryResponseBytes.toLong() to ordinaryResponseFrames.toLong()
        "pq_transparent" -> pqResponseBytes.toLong() to pqResponseFrames.toLong()
        else -> null
    }
}
