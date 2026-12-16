package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class CanonicalPairedVotingReviewTest {
    private val binding = "41".repeat(32)

    private fun freshReview(
        count: Int = 2,
        network: String = "mainnet",
        duplicateDigest: Boolean = false,
        reversedOrdinals: Boolean = false,
    ): MutableMap<String, Any?> {
        val members = List(count) { index ->
            mapOf("ordinal" to (if (reversedOrdinals) count - 1 - index else index), "review" to mapOf(
                "schema_version" to 2, "request_id" to "$index".repeat(64),
                "request_digest" to (if (duplicateDigest) "1" else "${index + 1}").repeat(64),
                "review_hash" to binding,
                "network" to network, "account_commitment" to binding,
                "consensus_branch_id" to 12345, "round_id" to "51".repeat(32),
                "round_name" to "Fresh scanned round", "snapshot_height" to 4_234_567,
                "raw_amount_zat" to 26_000_000L, "delegated_amount_zat" to 25_000_000L,
                "ballot_count" to 2, "hotkey_address" to "u1freshpublicrecipient",
                "hotkey_receiver" to "61".repeat(43), "effect_hash" to binding,
                "shielded_sighash" to binding, "context_digest" to binding,
                "required_signatures" to listOf(mapOf("pool" to "ironwood", "action_index" to 0)),
            ))
        }
        return mutableMapOf(
            "schema_version" to 1, "profile" to "signing_request", "purpose" to "voting_delegation",
            "operation_id" to binding, "request_digest" to "42".repeat(32), "network" to network,
            "account_commitment" to binding, "member_count" to count, "review_binding" to binding,
            "projected_response_geometry" to mapOf("canonical_bytes" to 500, "fragment_count" to 2,
                "max_qr_side" to null, "qr_payload_bytes" to null),
            "content" to mapOf("round_id" to "51".repeat(32), "round_name" to "Fresh scanned round",
                "snapshot_height" to 4_234_567, "hotkey_address" to "u1freshpublicrecipient",
                "hotkey_receiver" to "61".repeat(43), "raw_amount_zat" to count * 26_000_000L,
                "delegated_amount_zat" to count * 25_000_000L, "ballot_count" to count * 2,
                "members" to members),
        )
    }

    @Test fun `profile selection preserves ordinary and rejects open voting variants`() {
        assertEquals(CanonicalPairedProfile.ORDINARY, CanonicalPairedProfile.parse(null))
        assertEquals(CanonicalPairedProfile.ORDINARY, CanonicalPairedProfile.parse("ordinary"))
        assertEquals(CanonicalPairedProfile.VOTING_SINGLE, CanonicalPairedProfile.parse("voting-single"))
        assertEquals(CanonicalPairedProfile.VOTING_MULTI, CanonicalPairedProfile.parse("voting-multi"))
        for (value in listOf("", "voting", "voting-three", "payment")) {
            assertThrows(IllegalArgumentException::class.java) { CanonicalPairedProfile.parse(value) }
        }
    }

    @Test fun `facts come from this native review on either network`() {
        for (network in listOf("mainnet", "testnet")) {
            val facts = CanonicalPairedVotingFacts.fromNative(
                CanonicalPairedProfile.VOTING_MULTI, freshReview(network = network), network,
            )
            assertEquals("Fresh scanned round", facts.roundName)
            assertEquals(4_234_567L, facts.snapshotHeight)
            assertEquals("u1freshpublicrecipient", facts.hotkeyAddress)
            assertEquals(50_000_000L, facts.delegatedAmountZat)
            assertEquals(52_000_000L, facts.rawAmountZat)
            assertEquals(listOf(25_000_000L, 25_000_000L), facts.memberDelegatedAmountsZat)
            assertEquals(listOf("1".repeat(64), "2".repeat(64)), facts.memberRequestDigests)
        }
        assertEquals(1, CanonicalPairedVotingFacts.fromNative(
            CanonicalPairedProfile.VOTING_SINGLE, freshReview(count = 1), "mainnet",
        ).memberDelegatedAmountsZat.size)
    }

    @Test fun currentRustReviewsPreserveMemberOrderAndIdentity() {
        for ((family, profile) in listOf(
            "single" to CanonicalPairedProfile.VOTING_SINGLE,
            "multi" to CanonicalPairedProfile.VOTING_MULTI,
        )) {
            val root = IndependentAdapterCaptures.review("voting", family)
            val facts = CanonicalPairedVotingFacts.fromNative(profile, root, "mainnet")
            val members = (root["content"] as Map<*, *>)["members"] as List<*>
            assertEquals(profile.votingMembers, members.size)
            assertEquals(members.map { ((it as Map<*, *>)["review"] as Map<*, *>)["request_digest"] },
                facts.memberRequestDigests)
        }
    }

    @Test fun `foreign network member count and payment purpose fail before approval`() {
        for (root in listOf(
            freshReview(network = "testnet"),
            freshReview().also { it["purpose"] = "payment" },
            freshReview().also { it["final_round"] = false },
            freshReview().also { it["round_index"] = 1 },
            freshReview().also { it.remove("member_count") },
            freshReview().also { it["roundCount"] = 2 },
            freshReview().also { it["member_count"] = 1 },
            freshReview().also { it["round_index"] = 0 },
            freshReview().also { it["final_round"] = true },
            freshReview().also { it["roundCount"] = 1 },
            freshReview(reversedOrdinals = true),
            freshReview().also { it["extra"] = true },
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                CanonicalPairedVotingFacts.fromNative(CanonicalPairedProfile.VOTING_MULTI, root, "mainnet")
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedVotingFacts.fromNative(CanonicalPairedProfile.ORDINARY, freshReview(), "mainnet")
        }
    }

    @Test fun validSingleAndMultiReviewsCannotSwapProfiles() {
        for ((profile, review) in listOf(
            CanonicalPairedProfile.VOTING_MULTI to freshReview(count = 1),
            CanonicalPairedProfile.VOTING_SINGLE to freshReview(count = 2),
        )) {
            val error = assertThrows(IllegalArgumentException::class.java) {
                CanonicalPairedVotingFacts.fromNative(profile, review, "mainnet")
            }
            assertEquals("wrong_voting_profile", error.message)
        }
    }

    @Test fun duplicateMemberDigestsCannotReachApproval() {
        val error = assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedVotingFacts.fromNative(
                CanonicalPairedProfile.VOTING_MULTI, freshReview(duplicateDigest = true), "mainnet",
            )
        }
        assertEquals("duplicate_voting_member", error.message)
    }

    @Test fun `review and replay cannot obtain an extra protected read or prompt`() {
        CanonicalPairedVotingFacts.requireAuthorization(0, emptyList(), approved = false)
        repeat(2) {
            CanonicalPairedVotingFacts.requireAuthorization(1, listOf("presented", "resolved"), approved = true)
        }
        for ((reads, events) in listOf(
            0 to emptyList(), 2 to listOf("presented", "resolved"),
            1 to listOf("resolved", "presented"),
            1 to listOf("presented", "resolved", "presented", "resolved"),
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                CanonicalPairedVotingFacts.requireAuthorization(reads, events, approved = true)
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            CanonicalPairedVotingFacts.requireAuthorization(1, emptyList(), approved = false)
        }
    }
}
