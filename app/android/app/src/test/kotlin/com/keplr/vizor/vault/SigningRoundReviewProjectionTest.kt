package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
@org.robolectric.annotation.Config(manifest = org.robolectric.annotation.Config.NONE, sdk = [35])
class SigningRoundReviewProjectionTest {
    private fun projection(memberCount: Int = 2): MutableMap<String, Any?> {
        // Repeat the captured member with a fractional voting unit to exercise per-member rounding.
        val root = IndependentAdapterCaptures.review("voting", "single").toMutableMap()
        val content = root.getValue("content") as Map<*, *>
        val template = (content["members"] as List<*>).single() as Map<*, *>
        val review = template["review"] as Map<*, *>
        val member = review.toMutableMap().apply { put("raw_amount_zat", 19_000_000) }
        root["member_count"] = memberCount
        root["content"] = content.toMutableMap().apply {
            put("raw_amount_zat", 19_000_000L * memberCount)
            put("delegated_amount_zat", ResponseLimits.votingUnitZat.toLong() * memberCount)
            put("ballot_count", memberCount)
            put("members", List(memberCount) { mapOf("ordinal" to it, "review" to member) })
        }
        return root
    }

    private fun valid(value: Map<String, Any?>) = signingRoundReviewFacts(value) != null

    @Test fun projectsNativeNu9Reviews() {
        val root = checkNotNull(System.getProperty("vault.nu9Reviews"))
        for (name in listOf("self_upgrade", "pay_and_upgrade", "pay_and_upgrade_max", "pq_shielded")) {
            val raw = java.io.File(root, "$name.json").readText()
            val review = IndependentNativeReviews.fields(org.json.JSONObject(raw))
            val facts = checkNotNull(signingRoundReviewFacts(review))
            val switching = name != "pq_shielded"
            assertEquals("testnet", review["network"])
            assertEquals(if (switching) "key_switch" else name, review["purpose"])
            assertEquals(switching, facts.keySwitch)
            assertEquals(1, facts.memberCount)
            assertEquals(review["operation_id"], facts.operationId)
            assertEquals(review["request_digest"], facts.requestDigest)
            assertEquals(if (switching) 131072 else 9098, facts.canonicalBytes)
            assertEquals(if (switching) 149 else 11, facts.fragmentCount)
        }
    }

    @Test fun onlyKeySwitchAllowsShorterPrimaryOnlyResponses() {
        val root = mapOf("operation_id" to "op", "request_digest" to "digest", "member_count" to 1,
            "projected_response_geometry" to mapOf("canonical_bytes" to 131072, "fragment_count" to 149),
            "content" to mapOf("response_size_is_upper_bound" to true))
        val facts = checkNotNull(signingRoundReviewFacts(root + ("purpose" to "key_switch")))
        val proof = RoundResponseMetadata("digest", "hash", 1, 55000, 63, emptyList<Int>(), 63)
        assertTrue(facts.matches(proof))
        assertTrue(facts.matches(proof.copy(canonicalBytes = 63 * 882)))
        assertFalse(facts.matches(proof.copy(canonicalBytes = 63 * 882 + 1)))
        assertFalse(facts.matches(proof.copy(frameCount = 64)))
        assertFalse(facts.matches(proof.copy(canonicalBytes = 131073)))
        assertFalse(facts.matches(proof.copy(frameCount = 150)))
        assertFalse(facts.matches(proof.copy(coarserFrameCounts = listOf(126))))
        assertFalse(facts.matches(proof.copy(requestDigest = "other")))
        assertFalse(checkNotNull(signingRoundReviewFacts(root + ("purpose" to "pq_shielded"))).matches(proof))
    }

    @Test fun coinRoundForwardsBothTexMembers() {
        val root = checkNotNull(System.getProperty("vault.independentAdapterContracts"))
        val raw = java.io.File(root, "coin-linked_tex.json").readText()
        val review = IndependentNativeReviews.fields(org.json.JSONObject(raw))
        val facts = checkNotNull(signingRoundReviewFacts(review))
        assertEquals(2, facts.memberCount)
        assertEquals(review["request_digest"], facts.requestDigest)
    }

    @Test fun leavesVotingArithmeticToRust() {
        val root = projection()
        root["content"] = (root["content"] as Map<*, *>).toMutableMap().apply {
            put("delegated_amount_zat", 37_500_000)
        }
        assertTrue(valid(root))
    }

    @Test fun rejectsTheHistoricalPresentationDtoWithoutRewritingItsPinnedBytes() {
        val bytes = javaClass.getResourceAsStream("/round-review-schema2.json")!!.use { it.readBytes() }
        assertEquals(6592, bytes.size)
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }
        assertEquals("28497d694040cb5f55e9cc6571dd46bfe3d2b326de0a9d0c320ef1031ae1411b", digest)
        val projection = storedSchema2PaymentReviewProjection()
        assertEquals(1, projection["roundCount"])
        assertFalse(valid(projection))
    }

    @Test fun paymentFeeWarningSemanticsBelongToThePreparedProducer() {
        val original = IndependentAdapterCaptures.review("ordinary-send")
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
        fun accepted(value: Map<String, Any?>) = valid(value)
        assertTrue(accepted(projected(false, false)))
        // producer_row_09_payment_fee_warning owns aggregate/member agreement.
        assertTrue(accepted(projected(true, true)))
        for ((top, member) in listOf(false to true, true to false, 1 to false)) {
            assertTrue(accepted(projected(top, member)))
        }
        // producer_row_05_payment_schema_booleans owns nested schema/Boolean semantics.
        assertTrue(accepted(projected(false, "false")))
        assertTrue(accepted(projected(false, false, omitMember = true)))
    }
    @Test fun paymentChangeWarningsRemainUnmodifiedWithoutRecomputingProducerSemantics() {
        val original = IndependentAdapterCaptures.review("ordinary-send")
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
        fun accepted(value: Map<String, Any?>) = valid(value)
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
        assertTrue(accepted(projected(null, false, false)))
        assertTrue(accepted(projected(false, null, false)))
        assertTrue(accepted(projected(false, false, null)))
        assertTrue(accepted(projected(false, false, false, omitEnvelope = true)))
        assertTrue(accepted(projected(false, false, false, omitCandidate = true)))
        assertTrue(accepted(projected(false, false, false, extraEnvelopeKey = true)))
    }

    @Test fun opaqueOutputSemanticsBelongToThePreparedProducer() {
        val original = IndependentAdapterCaptures.review("ordinary-send")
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
        fun accepted(value: Map<String, Any?>) = valid(value)
        assertTrue(accepted(projected(emptyList<Any>())))
        assertTrue(accepted(projected(listOf(mapOf("pool" to "orchard", "count" to 1)))))
        for (invalid in listOf<Any?>(null, false, 1, "[]", listOf(mapOf("pool" to "orchard", "count" to 0)))) {
            assertTrue(accepted(projected(invalid)))
        }
        // producer_row_08_payment_opaque_outputs proves the real producer rejection.
        assertTrue(accepted(projected(emptyList<Any>(), omit = true)))
        assertTrue(accepted(projected(emptyList<Any>(), onEnvelope = true)))
        assertTrue(accepted(projected(emptyList<Any>(), onContent = true)))
    }

    @Test fun extractsCorrelationFacts() {
        val root = projection()
        val geometry = root.getValue("projected_response_geometry") as Map<*, *>
        val facts = requireNotNull(signingRoundReviewFacts(root))
        assertEquals(root["operation_id"], facts.operationId)
        assertEquals(root["request_digest"], facts.requestDigest)
        assertEquals(2, facts.memberCount)
        assertEquals((geometry["canonical_bytes"] as Number).toInt(), facts.canonicalBytes)
        assertEquals((geometry["fragment_count"] as Number).toInt(), facts.fragmentCount)
        for (key in listOf("operation_id", "request_digest")) {
            assertFalse(key, valid(projection().also { it.remove(key) }))
            assertFalse(key, valid(projection().also { it[key] = 1 }))
        }
        for (key in listOf("member_count", "projected_response_geometry")) {
            assertFalse(key, valid(projection().also { it.remove(key) }))
        }
    }

}
