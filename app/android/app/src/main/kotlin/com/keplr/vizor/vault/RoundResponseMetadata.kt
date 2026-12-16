package com.keplr.vizor.vault

internal fun signingRoundResponseFrameCountAllowed(count: Int): Boolean = count in 1..ResponseLimits.maximumFrames

/** Public response facts only; the retained native response pair stays in the adapter. */
internal data class RoundResponseMetadata(
    val requestDigest: String,
    val aggregateReviewHash: String,
    val itemCount: Int,
    val canonicalBytes: Int,
    val frameCount: Int,
    val maxSide: Int,
    /** Rust's schedule: the coarser cycles after the primary one, then the primary playback's repair tail. */
    val coarserFrameCounts: List<Int>,
    val repairFrameCount: Int,
) {
    private val repairSlot: Int = frameCount + coarserFrameCounts.sum()

    fun countForSlot(index: Int): Int? {
        if (index < 0) return null
        var position = index
        for (count in listOf(frameCount) + coarserFrameCounts) {
            if (position < count) return count
            position -= count
        }
        return frameCount.takeIf { position < repairFrameCount }
    }

    /** Whether a slot shows the primary density, whose side the metadata bounds. */
    fun isPrimarySlot(index: Int): Boolean =
        index in 0 until frameCount || index - repairSlot in 0 until repairFrameCount

    companion object {
        fun parse(root: Map<String, Any?>, operation: String): RoundResponseMetadata {
            fun invalid(): Nothing = throw VaultFailure(VaultFailureCode.NATIVE)
            fun integer(name: String, range: IntRange): Int {
                val value = when (val raw = root[name]) { is Int -> raw.toLong(); is Long -> raw; else -> invalid() }
                if (value !in range.first.toLong()..range.last.toLong()) invalid()
                return value.toInt()
            }
            fun digest(name: String): String = (root[name] as? String)?.takeIf {
                it.length == 64 && it.all { char -> char in "0123456789abcdef" }
            } ?: invalid()
            if (root.keys != setOf("ok", "kind", "protocolVersion", "operationId", "requestDigest",
                    "aggregateReviewHash", "itemCount", "canonicalBytes", "frameCount", "maxSide",
                    "coarserFrameCounts", "repairFrameCount") ||
                root["ok"] != true || root["kind"] != "signingRoundResponse" ||
                integer("protocolVersion", 1..1) != 1 || root["operationId"] != operation) invalid()
            val side = integer("maxSide", 21..ResponseLimits.maximumSide)
            if (side % 4 != 1) invalid()
            val frames = integer("frameCount", 1..ResponseLimits.maximumFrames)
            // Rust derives the schedule; this only bounds it. Each coarser cycle is longer than
            // the one before and within the fragment cap. A repair tail shows at most two slots for
            // each unique fragment that the cycles leave a receiver.
            val coarser = (root["coarserFrameCounts"] as? List<*>)?.takeIf { it.size <= ResponseLimits.maximumCoarserCycles } ?: invalid()
            var previous = frames
            val counts = coarser.map {
                val count = when (it) { is Int -> it.toLong(); is Long -> it; else -> invalid() }
                if (count <= previous || count > ResponseLimits.maximumCycleFrames) invalid()
                previous = count.toInt()
                count.toInt()
            }
            if (counts.size == 2 && counts.first() > ResponseLimits.maximumFirstOfPair) invalid()
            val originals = frames + counts.sum()
            val unique = if (frames <= ResponseLimits.compactResponseFrames)
                ResponseLimits.compactResponseUniqueFragments else ResponseLimits.responseUniqueFragments
            val budget = unique - originals
            val repair = integer("repairFrameCount", 0..ResponseLimits.repairSlotsPerFragment * budget)
            if (repair > ResponseLimits.maximumResponseSlots - originals) invalid()
            return RoundResponseMetadata(digest("requestDigest"), digest("aggregateReviewHash"),
                integer("itemCount", 1..ResponseLimits.maximumMembers), integer("canonicalBytes", 1..ResponseLimits.maximumEnvelopeBytes), frames, side,
                counts, repair)
        }
    }
}
