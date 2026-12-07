package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SigningRoundReviewProjectionTest {
    private fun projection(memberCount: Int = 2): MutableMap<String, Any?> {
        val digest = "12".repeat(32)
        fun member(index: Int) = mapOf(
            "global_ordinal" to index,
            "review" to mapOf(
                "schema_version" to 2, "request_id" to digest, "request_digest" to digest, "review_hash" to digest,
                "network" to "testnet", "account_commitment" to digest, "consensus_branch_id" to 1L,
                "round_id" to digest, "round_name" to "Public synthetic round", "snapshot_height" to 3_500_000,
                "raw_amount_zat" to 19_000_000, "delegated_amount_zat" to 12_500_000, "ballot_count" to 1,
                "hotkey_address" to "utest1publicsynthetic", "hotkey_receiver" to "13".repeat(43),
                "effect_hash" to digest, "shielded_sighash" to digest, "context_digest" to digest,
                "required_signatures" to listOf(mapOf("pool" to "ironwood", "action_index" to 0)),
            ),
        )
        return mutableMapOf(
            "schema_version" to 2, "profile" to "signing_round_v1", "purpose" to "voting_delegation",
            "operation_id" to digest, "manifest_digest" to digest, "round_index" to 0, "roundCount" to 1, "first_ordinal" to 0, "end_ordinal" to memberCount,
            "expected_prefix_digest" to null, "projected_prefix_digest" to digest, "final_round" to true, "review_binding" to digest,
            "projected_response_geometry" to mapOf("canonical_bytes" to 500, "fragment_count" to 2, "max_qr_side" to null, "qr_payload_bytes" to null),
            "content" to mapOf("round_id" to digest, "round_name" to "Public synthetic round", "snapshot_height" to 3_500_000,
                "hotkey_address" to "utest1publicsynthetic", "hotkey_receiver" to "13".repeat(43),
                "raw_amount_zat" to 19_000_000L * memberCount, "delegated_amount_zat" to 12_500_000L * memberCount, "ballot_count" to memberCount,
                "members" to List(memberCount) { member(it) }),
        )
    }
    private fun valid(value: Map<String, Any?>) = validSigningRoundReview(value, "12".repeat(32)) { "testnet" }

    @Test fun acceptsClosedVotingProjectionWithPerBundleRounding() {
        assertTrue(valid(projection()))
    }

    @Test fun acceptsTheStoredPresentationDtoWithPinnedProjectionBytes() {
        val bytes = javaClass.getResourceAsStream("/round-review-schema2.json")!!.use { it.readBytes() }
        assertEquals(6588, bytes.size)
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }
        assertEquals("21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b", digest)
        val projection = storedSchema2PaymentReviewProjection()
        assertEquals(1, projection["roundCount"])
        assertTrue(validSigningRoundReview(projection, projection["review_binding"] as String) { "mainnet" })
    }

    @Test fun paymentFeeWarningsRequireNativeBooleansAndAnyMemberAgreement() {
        val original = storedSchema2PaymentReviewProjection()
        fun projected(top: Any?, memberFlag: Any?, omitMember: Boolean = false): Map<String, Any?> {
            @Suppress("UNCHECKED_CAST")
            val content = (original["content"] as Map<String, Any?>).toMutableMap()
            @Suppress("UNCHECKED_CAST")
            val members = (content["members"] as List<Map<String, Any?>>).map { member ->
                @Suppress("UNCHECKED_CAST")
                val review = (member["review"] as Map<String, Any?>).toMutableMap()
                if (omitMember) review.remove("fee_above_standard") else review["fee_above_standard"] = memberFlag
                member + ("review" to review)
            }
            content["members"] = members
            if (top == null) content.remove("fee_above_standard") else content["fee_above_standard"] = top
            return original + ("content" to content)
        }
        fun accepted(value: Map<String, Any?>) = validSigningRoundReview(value,
            original["review_binding"] as String) { "mainnet" }
        assertTrue(accepted(projected(false, false)))
        // Android checks the native boolean contract, not a second fee policy.
        assertTrue(accepted(projected(true, true)))
        for ((top, member) in listOf(false to true, true to false, 1 to false, false to "false", null to false)) {
            assertFalse(accepted(projected(top, member)))
        }
        assertFalse(accepted(projected(false, false, omitMember = true)))
    }
    @Test fun paymentChangeWarningsKeepTerminalEnvelopesSeparateFromNestedCandidates() {
        val original = storedSchema2PaymentReviewProjection()
        // Structural parser variants only; never rewrite the stored projection resource, hashes or bindings.
        fun projected(top: Any?, terminalFlag: Any?, candidateFlag: Any?, omitEnvelope: Boolean = false,
            omitCandidate: Boolean = false, extraEnvelopeKey: Boolean = false): Map<String, Any?> {
            @Suppress("UNCHECKED_CAST")
            val content = (original["content"] as Map<String, Any?>).toMutableMap()
            @Suppress("UNCHECKED_CAST")
            val members = (content["members"] as List<Map<String, Any?>>).map { member ->
                @Suppress("UNCHECKED_CAST")
                val review = (member["review"] as Map<String, Any?>).toMutableMap()
                if (omitCandidate) review.remove("change_index_unusual") else review["change_index_unusual"] = candidateFlag
                member.toMutableMap().apply {
                    this["review"] = review
                    if (omitEnvelope) remove("change_index_unusual") else this["change_index_unusual"] = terminalFlag
                    if (extraEnvelopeKey) this["extra"] = false
                }
            }
            content["members"] = members
            if (top == null) content.remove("change_index_unusual") else content["change_index_unusual"] = top
            return original + ("content" to content)
        }
        fun accepted(value: Map<String, Any?>) = validSigningRoundReview(value,
            original["review_binding"] as String) { "mainnet" }
        // A high-index candidate consumed by a later round has no terminal warning.
        assertTrue(accepted(projected(false, false, true)))
        assertTrue(accepted(projected(true, true, true)))
        assertTrue(accepted(projected(false, false, false)))
        for (invalid in listOf<Any?>(null, "false", 0, 1, 0.0, emptyList<Boolean>())) {
            assertFalse(accepted(projected(invalid, false, false)))
            assertFalse(accepted(projected(false, invalid, false)))
            assertFalse(accepted(projected(false, false, invalid)))
        }
        assertFalse(accepted(projected(false, false, false, omitEnvelope = true)))
        assertFalse(accepted(projected(false, false, false, omitCandidate = true)))
        assertFalse(accepted(projected(false, false, false, extraEnvelopeKey = true)))
    }

    @Test fun paymentOpaqueZerosAreRequiredOnRawMembersWithoutAggregateOrEnvelopeFields() {
        val original = storedSchema2PaymentReviewProjection()
        fun projected(opaque: Any?, omit: Boolean = false, onEnvelope: Boolean = false,
            onContent: Boolean = false): Map<String, Any?> {
            @Suppress("UNCHECKED_CAST")
            val content = (original["content"] as Map<String, Any?>).toMutableMap()
            @Suppress("UNCHECKED_CAST")
            val members = (content["members"] as List<Map<String, Any?>>).map { member ->
                @Suppress("UNCHECKED_CAST")
                val review = (member["review"] as Map<String, Any?>).toMutableMap()
                if (omit) review.remove("opaque_zero_outputs") else review["opaque_zero_outputs"] = opaque
                member.toMutableMap().apply {
                    this["review"] = review
                    if (onEnvelope) this["opaque_zero_outputs"] = emptyList<Any>()
                }
            }
            content["members"] = members
            if (onContent) content["opaque_zero_outputs"] = emptyList<Any>()
            return original + ("content" to content)
        }
        fun accepted(value: Map<String, Any?>) = validSigningRoundReview(value,
            original["review_binding"] as String) { "mainnet" }
        assertTrue(accepted(projected(emptyList<Any>())))
        assertTrue(accepted(projected(listOf(mapOf("pool" to "orchard", "count" to 1)))))
        for (invalid in listOf<Any?>(null, false, 1, "[]", listOf(mapOf("pool" to "orchard", "count" to 0)))) {
            assertFalse(accepted(projected(invalid)))
        }
        assertFalse(accepted(projected(emptyList<Any>(), omit = true)))
        assertFalse(accepted(projected(emptyList<Any>(), onEnvelope = true)))
        assertFalse(accepted(projected(emptyList<Any>(), onContent = true)))
    }

    @Test fun paymentRoundAcceptsAPostQuantumMemberWithoutReadingItsOutputs() {
        val digest = "12".repeat(32)
        val member = mapOf(
            "schema_version" to 3, "kind" to "pq_transparent", "network" to "testnet", "account_commitment" to digest,
            "expiry_height" to 5_000_100, "input_zat" to 1_500_000, "fee_zat" to 265_000, "fee_above_standard" to false,
            "change_index_unusual" to false, "inputs" to emptyList<Any>(), "opaque_zero_outputs" to emptyList<Any>(),
            "outputs" to listOf(
                mapOf("kind" to "transparent", "address" to "tm", "amount_zat" to 500_000, "claimed_change" to false),
                mapOf("kind" to "pq_transparent", "address" to "tutest1", "amount_zat" to 735_000, "claimed_change" to true),
            ),
        )
        val content = mapOf(
            "fee_zat" to 265_000, "fee_above_standard" to false, "change_index_unusual" to false, "total_leaving_zat" to 765_000,
            "pools" to listOf(mapOf("pool" to "transparent", "input_zat" to 1_500_000, "owned_output_zat" to 735_000,
                "external_output_zat" to 500_000, "net_zat" to "765000")),
            "verified_intermediates" to emptyList<Any>(),
            "members" to listOf(mapOf("global_ordinal" to 0, "change_index_unusual" to false, "review" to member)),
        )
        val review = projection(1) + mapOf(
            "purpose" to "payment", "content" to content,
            "projected_response_geometry" to mapOf("canonical_bytes" to 7_890, "fragment_count" to 20,
                "max_qr_side" to null, "qr_payload_bytes" to null),
        )
        assertTrue(valid(review))
    }

    @Test fun publicKeyRequestHasItsOwnPurposeAndNoAmount() {
        val member = mapOf("global_ordinal" to 0, "review" to mapOf(
            "network" to "testnet", "account_commitment" to "12".repeat(32), "key_count" to 10))
        fun review(content: Map<String, Any?>) = projection(1) + mapOf("purpose" to "pq_keys", "content" to content)
        val content = mapOf("members" to listOf(member))
        assertTrue(valid(review(content)))
        assertFalse(valid(review(content + ("total_leaving_zat" to 0))))
        assertFalse(valid(review(content) + ("purpose" to "payment")))
    }

    @Test fun derivedProjectionBoundsFortyMembersIndependentlyOfLogicalRoundCount() {
        assertTrue(valid(projection(40)))
        assertFalse(valid(projection(41)))
        assertFalse(valid(projection(0)))
        assertTrue(valid(projection(40).also { it["roundCount"] = 41; it["final_round"] = false }))
    }

    @Test fun derivedRoundProjectionAcceptsThirtyTwoFragmentsAndRejectsThirtyThree() {
        fun geometry(count: Any, bytes: Int = 12_651) = mapOf("canonical_bytes" to bytes,
            "fragment_count" to count, "max_qr_side" to null, "qr_payload_bytes" to null)
        for (count in listOf(1, 12, 13, 32)) {
            assertTrue(valid(projection(40).also { it["projected_response_geometry"] = geometry(count) }))
        }
        assertTrue(valid(projection(40).also { it["projected_response_geometry"] = geometry(32, 12_747) }))
        for (count in listOf<Any>(0, -1, 33, 32.0, true, Long.MAX_VALUE)) {
            assertFalse(valid(projection(40).also { it["projected_response_geometry"] = geometry(count) }))
        }
    }

    @Test fun rejectsOldSchemaPurposeSubstitutionAndUnknownFields() {
        for ((key, value) in listOf("schema_version" to 1, "purpose" to "payment", "extra" to 1, "round_index" to true)) {
            assertFalse(key, valid(projection().also { it[key] = value }))
        }
    }
    @Test fun rejectsAggregateRoundingOverflowAndPrivateContextFields() {
        for ((key, value) in listOf("delegated_amount_zat" to 37_500_000, "ballot_count" to Long.MAX_VALUE,
            "real_notes" to emptyList<Any>(), "round_name" to "A\nB", "raw_amount_zat" to 38_000_000.0)) {
            val root = projection()
            @Suppress("UNCHECKED_CAST") val content = (root["content"] as Map<String, Any?>).toMutableMap()
            content[key] = value; root["content"] = content
            assertFalse(key, valid(root))
        }
    }
    @Test fun roundCountUsesTheNativeCamelCaseFieldAndExactRoundPosition() {
        assertTrue(valid(projection()))
        assertFalse(valid(projection().also { it.remove("roundCount") }))
        assertFalse(valid(projection().also { it["round_count"] = it.remove("roundCount") }))
        for (count in listOf<Any>(0, -1, 1.0, true, 0x1_0000_0000L)) {
            assertFalse(valid(projection().also { it["roundCount"] = count }))
        }
        assertFalse(valid(projection().also { it["roundCount"] = 2 }))
        assertFalse(valid(projection().also { it["final_round"] = false }))
        assertFalse(valid(projection().also { it["round_index"] = 1; it["expected_prefix_digest"] = "12".repeat(32) }))
        assertTrue(valid(projection().also { it["roundCount"] = 2; it["final_round"] = false }))
        assertTrue(valid(projection().also { it["roundCount"] = 41; it["final_round"] = false }))
        assertTrue(valid(projection().also { it["roundCount"] = 0xffff_ffffL; it["final_round"] = false }))
        assertTrue(valid(projection().also {
            it["round_index"] = 1; it["roundCount"] = 2; it["expected_prefix_digest"] = "12".repeat(32)
        }))
    }

    @Test fun rejectsForeignNetworkAndNonCanonicalCoordinates() {
        val root = projection()
        @Suppress("UNCHECKED_CAST") val content = (root["content"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST") val members = (content["members"] as List<Map<String, Any?>>).toMutableList()
        @Suppress("UNCHECKED_CAST") val review = (members[1]["review"] as Map<String, Any?>).toMutableMap()
        review["network"] = "mainnet"
        members[1] = mapOf("global_ordinal" to 1, "review" to review)
        content["members"] = members; root["content"] = content
        assertFalse(valid(root))
        review["network"] = "testnet"; members[1] = mapOf("global_ordinal" to 0, "review" to review)
        assertFalse(valid(root))
    }
    @Test fun boundsResponseEnvelopeAndExpectedPrefixByRound() {
        fun geometry(bytes: Int) = mapOf("canonical_bytes" to bytes, "fragment_count" to 2, "max_qr_side" to null, "qr_payload_bytes" to null)
        assertTrue(valid(projection().also { it["projected_response_geometry"] = geometry(70 * 1024) }))
        assertFalse(valid(projection().also { it["projected_response_geometry"] = geometry(70 * 1024 + 1) }))
        assertFalse(valid(projection().also { it["expected_prefix_digest"] = "12".repeat(32) }))
        assertFalse(valid(projection().also { it["round_index"] = 1 }))
        assertTrue(valid(projection().also { it["round_index"] = 1; it["roundCount"] = 2; it["expected_prefix_digest"] = "12".repeat(32) }))
    }

}
