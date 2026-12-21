package com.keplr.vizor.vault

/** Public response facts as Rust derived them; the retained native response pair stays in the adapter. */
internal data class RoundResponseMetadata(
    val requestDigest: String,
    val aggregateReviewHash: String,
    val itemCount: Int,
    val canonicalBytes: Int,
    val frameCount: Int,
    /** Rust's schedule: the coarser cycles after the primary one, then the primary playback's repair tail. */
    val coarserFrameCounts: List<*>,
    val repairFrameCount: Int,
) {
    companion object {
        fun parse(root: Map<String, Any?>, operation: String): RoundResponseMetadata {
            fun invalid(): Nothing = throw VaultFailure(VaultFailureCode.NATIVE)
            fun integer(name: String) = root[name] as? Int ?: invalid()
            fun digest(name: String) = root[name] as? String ?: invalid()
            if (root["operationId"] != operation) invalid()
            return RoundResponseMetadata(digest("requestDigest"), digest("aggregateReviewHash"),
                integer("itemCount"), integer("canonicalBytes"), integer("frameCount"),
                root["coarserFrameCounts"] as? List<*> ?: invalid(), integer("repairFrameCount"))
        }
    }
}
