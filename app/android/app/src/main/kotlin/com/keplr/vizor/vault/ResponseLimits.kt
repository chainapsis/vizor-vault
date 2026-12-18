// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.
package com.keplr.vizor.vault

object ResponseLimits {
    const val maximumCoarserCycles = 2
    const val maximumCycleFrames = 128
    const val maximumEnvelopeBytes = 131072
    const val maximumFirstOfPair = 64
    const val maximumFrames = 219
    const val maximumMembers = 64
    const val maximumMetadataBytes = 4096
    const val maximumResponseSlots = 512
    const val maximumReviewBytes = 262144
    const val maximumSide = 117
    const val ordinaryResponseBytes = 57570
    const val ordinaryResponseFrames = 96
    const val pqResponseBytes = 131072
    const val pqResponseFrames = 219
    const val repairSlotsPerFragment = 2
    const val requestSourceParts = 256
    const val requestUniqueFragments = 512
    const val responseUniqueFragments = 512
    const val votingUnitZat = 12500000

    internal fun forReview(purpose: String?): Pair<Long, Long>? = when (purpose) {
        "payment" -> ordinaryResponseBytes.toLong() to ordinaryResponseFrames.toLong()
        "voting_delegation" -> ordinaryResponseBytes.toLong() to ordinaryResponseFrames.toLong()
        "pq_transparent" -> pqResponseBytes.toLong() to pqResponseFrames.toLong()
        else -> null
    }
}
