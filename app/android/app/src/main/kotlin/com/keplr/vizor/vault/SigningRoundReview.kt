package com.keplr.vizor.vault

/**
 * Correlation and response-geometry facts of one Rust signing review. Rust owns
 * the review contract and re-reads it strictly before export; Flutter decodes
 * it for display. The adapter only bounds the projected response QR here.
 */
internal class SigningRoundReviewFacts(
    val operationId: String,
    val requestDigest: String,
    val memberCount: Int,
    val canonicalBytes: Int,
    val fragmentCount: Int,
)

internal fun signingRoundReviewFacts(root: Map<String, Any?>): SigningRoundReviewFacts? {
    fun positive(value: Any?, max: Long): Int? = when (value) {
        is Int -> value.toLong()
        is Long -> value
        else -> null
    }?.takeIf { it in 1..max }?.toInt()
    val operationId = root["operation_id"] as? String ?: return null
    val requestDigest = root["request_digest"] as? String ?: return null
    val memberCount = positive(root["member_count"], ResponseLimits.maximumMembers.toLong()) ?: return null
    // Unclassified metadata has wider structural limits. The captured review already knows its purpose.
    val (maxBytes, maxFrames) = ResponseLimits.forReview(root["purpose"] as? String) ?: return null
    val geometry = root["projected_response_geometry"] as? Map<*, *> ?: return null
    if (geometry.keys != projectedResponseGeometryKeys ||
        geometry["max_qr_side"] != null || geometry["qr_payload_bytes"] != null) return null
    val canonicalBytes = positive(geometry["canonical_bytes"], maxBytes) ?: return null
    val fragmentCount = positive(geometry["fragment_count"], maxFrames) ?: return null
    return SigningRoundReviewFacts(operationId, requestDigest, memberCount, canonicalBytes, fragmentCount)
}
