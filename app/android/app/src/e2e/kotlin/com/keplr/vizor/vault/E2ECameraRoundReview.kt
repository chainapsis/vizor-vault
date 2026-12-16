package com.keplr.vizor.vault

/** Immutable public-fixture commitments from the existing native round observation. */
internal data class E2ECameraRoundReview(
    val reviewBinding: String,
    val operationId: String,
    val manifestDigest: String,
    val roundIndex: Long,
    val firstOrdinal: Long,
    val endOrdinal: Long,
    val finalRound: Boolean,
    val requestDigest: String,
    val reviewHash: String,
    val effectHash: String,
) {
    fun requireFixture(request: String, review: String, effect: String) {
        // round_fixture::single_request binds this fixture's operation to its request digest.
        check(operationId == request && roundIndex == 0L && firstOrdinal == 0L &&
            endOrdinal == 1L && finalRound && requestDigest == request &&
            reviewHash == review && effectHash == effect) { "Camera round differs from its fixture" }
    }

    fun requireSameRound(current: E2ECameraRoundReview) {
        check(this == current) { "Camera round observation changed after review" }
    }

    companion object {
        private val hash = Regex("^[0-9a-f]{64}$")

        fun from(review: Map<String, Any?>): E2ECameraRoundReview {
            fun objectValue(value: Any?): Map<*, *> = value as? Map<*, *>
                ?: error("Missing camera round object")
            fun digest(source: Map<*, *>, key: String): String =
                (source[key] as? String)?.takeIf(hash::matches)
                    ?: error("Invalid camera round digest")
            fun ordinal(source: Map<*, *>, key: String): Long {
                val value = source[key]
                check(value is Int || value is Long) { "Invalid camera round ordinal" }
                return (value as Number).toLong().also { check(it in 0..Int.MAX_VALUE.toLong()) }
            }
            val members = objectValue(review["content"])["members"] as? List<*>
                ?: error("Missing camera round members")
            check(members.size == 1) { "Camera fixture requires one round member" }
            val member = objectValue(members.single())
            val facts = objectValue(member["review"])
            val first = ordinal(review, "first_ordinal")
            val end = ordinal(review, "end_ordinal")
            check(end == first + 1 && ordinal(member, "global_ordinal") == first)
            return E2ECameraRoundReview(
                digest(review, "review_binding"), digest(review, "operation_id"),
                digest(review, "manifest_digest"), ordinal(review, "round_index"), first, end,
                review["final_round"] as? Boolean ?: error("Missing camera round finality"),
                digest(facts, "request_digest"), digest(facts, "review_hash"), digest(facts, "effect_hash"),
            )
        }
    }
}
