package com.keplr.vizor.vault

/**
 * Correlation and response-geometry facts of one Rust signing review. Rust owns
 * every bound and Flutter decodes the review for display.
 */
internal class SigningRoundReviewFacts(
    val operationId: String,
    val requestDigest: String,
    val memberCount: Int,
    val canonicalBytes: Int,
    val fragmentCount: Int,
    val keySwitch: Boolean,
) {
    fun matches(metadata: RoundResponseMetadata): Boolean {
        if (metadata.requestDigest != requestDigest || metadata.itemCount != memberCount) return false
        // The proof length is known only after signing. No other review uses an upper bound.
        return if (keySwitch) {
            metadata.canonicalBytes in 1..canonicalBytes && metadata.frameCount in 1..fragmentCount &&
                metadata.frameCount == 1 + (metadata.canonicalBytes - 1) / ResponseLimits.responseFragmentBytes &&
                metadata.coarserFrameCounts.isEmpty()
        } else {
            metadata.canonicalBytes == canonicalBytes && metadata.frameCount == fragmentCount
        }
    }
}

internal fun signingRoundReviewFacts(root: Map<String, Any?>): SigningRoundReviewFacts? {
    val geometry = root["projected_response_geometry"] as? Map<*, *> ?: return null
    return SigningRoundReviewFacts(
        root["operation_id"] as? String ?: return null,
        root["request_digest"] as? String ?: return null,
        root["member_count"] as? Int ?: return null,
        geometry["canonical_bytes"] as? Int ?: return null,
        geometry["fragment_count"] as? Int ?: return null,
        root["purpose"] == "key_switch" &&
            (root["content"] as? Map<*, *>)?.get("response_size_is_upper_bound") == true,
    )
}
