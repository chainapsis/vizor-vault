package com.keplr.vizor.vault

internal enum class CanonicalPairedProfile(val argument: String, val votingMembers: Int?) {
    ORDINARY("ordinary", null),
    VOTING_SINGLE("voting-single", 1),
    VOTING_MULTI("voting-multi", 2);

    val requestSource: String
        get() = when (this) {
            ORDINARY -> "companion-native-signing-round"
            VOTING_SINGLE, VOTING_MULTI -> "companion-native-voting-signing-round"
        }

    companion object {
        fun parse(value: String?): CanonicalPairedProfile =
            if (value == null) ORDINARY else entries.singleOrNull { it.argument == value }
                ?: throw IllegalArgumentException("invalid_canonical_profile")
    }
}

/** Public facts from this scan's native review; no immutable-corpus oracle. */
internal data class CanonicalPairedVotingFacts(
    val roundId: String,
    val roundName: String,
    val snapshotHeight: Long,
    val hotkeyAddress: String,
    val delegatedAmountZat: Long,
    val rawAmountZat: Long,
    val memberDelegatedAmountsZat: List<Long>,
    val memberRequestDigests: List<String>,
) {
    companion object {
        fun fromNative(
            profile: CanonicalPairedProfile,
            root: Map<String, Any?>,
            network: String,
        ): CanonicalPairedVotingFacts {
            val count = requireNotNull(profile.votingMembers) { "not_a_voting_profile" }
            val facts = requireNotNull(signingRoundReviewFacts(root)) { "invalid_native_voting_review" }
            require(root["network"] == network) { "wrong_native_voting_network" }
            require(root["purpose"] == "voting_delegation" && facts.memberCount == count) { "wrong_voting_profile" }
            // Rust re-reads the review strictly before export; this harness
            // only requires the complete member list in its declared order.
            val content = root.getValue("content") as Map<*, *>
            val envelopes = (content["members"] as List<*>).map { it as Map<*, *> }
            require(envelopes.size == count &&
                envelopes.withIndex().all { (index, member) -> (member["ordinal"] as? Number)?.toLong() == index.toLong() }) {
                "invalid_native_voting_review"
            }
            val members = envelopes.map { it["review"] as Map<*, *> }
            val digests = members.map { it["request_digest"] as String }
            require(digests.toSet().size == count) { "duplicate_voting_member" }
            return CanonicalPairedVotingFacts(
                roundId = content["round_id"] as String,
                roundName = content["round_name"] as String,
                snapshotHeight = (content["snapshot_height"] as Number).toLong(),
                hotkeyAddress = content["hotkey_address"] as String,
                delegatedAmountZat = (content["delegated_amount_zat"] as Number).toLong(),
                rawAmountZat = (content["raw_amount_zat"] as Number).toLong(),
                memberDelegatedAmountsZat = members.map {
                    (it["delegated_amount_zat"] as Number).toLong()
                },
                memberRequestDigests = digests,
            )
        }

        fun requireAuthorization(protectedReads: Int, events: List<String>, approved: Boolean) {
            require(protectedReads == if (approved) 1 else 0) { "unexpected_voting_protected_reads" }
            require(events == if (approved) listOf("presented", "resolved") else emptyList<String>()) {
                "unexpected_voting_authentication"
            }
        }
    }
}
