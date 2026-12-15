package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class SigningRoundReviewProjectionTest {
    private fun projection(memberCount: Int = 2): MutableMap<String, Any?> {
        val digest = "12".repeat(32)
        fun member(index: Int) = mapOf(
            "ordinal" to index,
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
            "schema_version" to 1, "profile" to "signing_request", "purpose" to "voting_delegation",
            "operation_id" to digest, "request_digest" to digest, "network" to "testnet",
            "account_commitment" to digest, "member_count" to memberCount, "review_binding" to digest,
            "projected_response_geometry" to mapOf("canonical_bytes" to 601, "fragment_count" to 2, "max_qr_side" to null, "qr_payload_bytes" to null),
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

    @Test fun rejectsTheHistoricalPresentationDtoWithoutRewritingItsPinnedBytes() {
        val bytes = javaClass.getResourceAsStream("/round-review-schema2.json")!!.use { it.readBytes() }
        assertEquals(6588, bytes.size)
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }
        assertEquals("21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b", digest)
        val projection = storedSchema2PaymentReviewProjection()
        assertEquals(1, projection["roundCount"])
        assertFalse(validSigningRoundReview(projection, projection["review_binding"] as String) { "mainnet" })
    }

    @Test fun paymentFeeWarningSemanticsBelongToThePreparedProducer() {
        val original = currentIndependentPaymentReviewProjection()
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
        // producer_row_09_payment_fee_warning owns aggregate/member agreement.
        assertTrue(accepted(projected(true, true)))
        for ((top, member) in listOf(false to true, true to false, 1 to false)) {
            assertTrue(accepted(projected(top, member)))
        }
        assertFalse(accepted(projected(null, false))) // Closed envelope extraction is still retained.
        // producer_row_05_payment_schema_booleans owns nested schema/Boolean semantics.
        assertTrue(accepted(projected(false, "false")))
        assertTrue(accepted(projected(false, false, omitMember = true)))
    }
    @Test fun paymentChangeWarningsRemainUnmodifiedWithoutRecomputingProducerSemantics() {
        val original = currentIndependentPaymentReviewProjection()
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
        // A high-index candidate consumed within the same independent request has no terminal warning.
        assertTrue(accepted(projected(false, false, true)))
        assertTrue(accepted(projected(true, true, true)))
        assertTrue(accepted(projected(false, false, false)))
        // producer_row_10_payment_change_index owns envelope/member warning semantics.
        for (invalid in listOf<Any?>("false", 0, 1, 0.0, emptyList<Boolean>())) {
            assertTrue(accepted(projected(invalid, false, false)))
            assertTrue(accepted(projected(false, invalid, false)))
            assertTrue(accepted(projected(false, false, invalid)))
        }
        assertFalse(accepted(projected(null, false, false)))
        assertTrue(accepted(projected(false, null, false)))
        assertTrue(accepted(projected(false, false, null)))
        assertFalse(accepted(projected(false, false, false, omitEnvelope = true)))
        assertTrue(accepted(projected(false, false, false, omitCandidate = true)))
        assertFalse(accepted(projected(false, false, false, extraEnvelopeKey = true)))
    }

    @Test fun opaqueOutputSemanticsBelongToThePreparedProducer() {
        val original = currentIndependentPaymentReviewProjection()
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
            assertTrue(accepted(projected(invalid)))
        }
        // producer_row_08_payment_opaque_outputs proves the real producer rejection.
        assertTrue(accepted(projected(emptyList<Any>(), omit = true)))
        assertFalse(accepted(projected(emptyList<Any>(), onEnvelope = true)))
        assertFalse(accepted(projected(emptyList<Any>(), onContent = true)))
    }

    @Test fun derivedProjectionBoundsCurrentRequestMembers() {
        assertTrue(valid(projection(ResponseLimits.maximumMembers)))
        assertFalse(valid(projection(ResponseLimits.maximumMembers + 1)))
        assertFalse(valid(projection(0)))
    }

    @Test fun paymentAndVotingUseTheirOwnResponseLimits() {
        for (review in listOf(projection(ResponseLimits.maximumMembers), currentIndependentPaymentReviewProjection())) {
            fun accepts(bytes: Any, frames: Any): Boolean {
                val geometry = mapOf("canonical_bytes" to bytes, "fragment_count" to frames,
                    "max_qr_side" to null, "qr_payload_bytes" to null)
                return validSigningRoundReview(review + ("projected_response_geometry" to geometry),
                    review["review_binding"] as String) { review["network"] as String }
            }
            // Structural ceilings are independent. Rust computes the exact fragment count.
            val bytes = ResponseLimits.ordinaryResponseBytes
            val frames = ResponseLimits.ordinaryResponseFrames
            for (count in listOf(1, 12, 13, 22, frames)) assertTrue(accepts(bytes, count))
            for (bad in listOf<Any>(0, -1, frames + 1, frames.toDouble(), true, Long.MAX_VALUE)) {
                assertFalse(accepts(bytes, bad))
            }
            for (bad in listOf<Any>(0, -1, bytes + 1, bytes.toDouble(), true, Long.MAX_VALUE)) {
                assertFalse(accepts(bad, 22))
            }
        }
    }

    @Test fun rejectsOldSchemaPurposeSubstitutionAndUnknownFields() {
        for ((key, value) in listOf("schema_version" to 3, "purpose" to "payment", "extra" to 1, "round_index" to true)) {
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
    @Test fun rejectsEveryRetiredAuthorityKeyEvenWhenNull() {
        for (key in listOf("manifest_digest", "round_index", "roundCount", "first_ordinal", "end_ordinal",
            "expected_prefix_digest", "projected_prefix_digest", "final_round")) {
            assertFalse(key, valid(projection().also { it[key] = null }))
        }
        for (count in listOf<Any>(0, -1, 1.0, true, 41, 0x1_0000_0000L)) {
            assertFalse(valid(projection().also { it["member_count"] = count }))
        }
        for (key in listOf("request_digest", "account_commitment", "network", "member_count")) {
            assertFalse(key, valid(projection().also { it.remove(key) }))
        }
    }

    @Test fun networkAccountAndLocalOrdinalMustMatchTheCurrentRequest() {
        val root = projection()
        @Suppress("UNCHECKED_CAST") val content = (root["content"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST") val members = (content["members"] as List<Map<String, Any?>>).toMutableList()
        @Suppress("UNCHECKED_CAST") val review = (members[1]["review"] as Map<String, Any?>).toMutableMap()
        review["network"] = "mainnet"
        members[1] = mapOf("ordinal" to 1, "review" to review)
        content["members"] = members; root["content"] = content
        assertFalse(valid(root))
        review["network"] = "testnet"; members[1] = mapOf("ordinal" to 0, "review" to review)
        assertFalse(valid(root))
        members[1] = mapOf("ordinal" to 1, "review" to review)
        assertTrue(valid(root))
        review["account_commitment"] = "34".repeat(32)
        assertFalse(valid(root))
        review["account_commitment"] = "12".repeat(32)
        assertFalse(valid(root + ("network" to "mainnet")))
    }
    @Test fun boundsResponseEnvelopeAndRejectsRetiredPrefixAuthority() {
        fun geometry(bytes: Int) = mapOf("canonical_bytes" to bytes, "fragment_count" to 2, "max_qr_side" to null, "qr_payload_bytes" to null)
        assertFalse(valid(projection().also { it["projected_response_geometry"] = geometry(70 * 1024) }))
        assertFalse(valid(projection().also { it["projected_response_geometry"] = geometry(70 * 1024 + 1) }))
        assertFalse(valid(projection().also { it["expected_prefix_digest"] = "12".repeat(32) }))
        assertFalse(valid(projection().also { it["round_index"] = 1 }))
        assertFalse(valid(projection().also { it["round_index"] = 1; it["roundCount"] = 2; it["expected_prefix_digest"] = "12".repeat(32) }))
    }

}
