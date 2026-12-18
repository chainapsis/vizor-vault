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
    const val maximumResponseBytes = 131072
    const val maximumResponseSlots = 512
    const val maximumReviewBytes = 262144
    const val maximumSide = 117
    const val repairSlotsPerFragment = 2
    const val requestSourceParts = 256
    const val requestUniqueFragments = 512
    const val responseUniqueFragments = 512
    const val votingUnitZat = 12500000

    internal fun supportsPurpose(purpose: String?): Boolean = when (purpose) {
        "payment", "voting_delegation", "pq_transparent" -> true
        else -> false
    }
}
