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
)

internal fun signingRoundReviewFacts(root: Map<String, Any?>): SigningRoundReviewFacts? {
    val geometry = root["projected_response_geometry"] as? Map<*, *> ?: return null
    return SigningRoundReviewFacts(
        root["operation_id"] as? String ?: return null,
        root["request_digest"] as? String ?: return null,
        root["member_count"] as? Int ?: return null,
        geometry["canonical_bytes"] as? Int ?: return null,
        geometry["fragment_count"] as? Int ?: return null,
    )
}
