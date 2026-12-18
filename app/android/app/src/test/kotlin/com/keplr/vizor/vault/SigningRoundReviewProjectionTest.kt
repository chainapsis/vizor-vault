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

    @Test fun coinRoundForwardsBothTexMembers() {
        val root = checkNotNull(System.getProperty("vault.independentAdapterContracts"))
        val raw = java.io.File(root, "coin-linked_tex.json").readText()
        val review = IndependentNativeReviews.fields(org.json.JSONObject(raw))
        val facts = checkNotNull(signingRoundReviewFacts(review))
        assertEquals(2, facts.memberCount)
        assertEquals(review["request_digest"], facts.requestDigest)
        assertFalse(valid(review + ("member_count" to 0)))
    }

    @Test fun unknownPurposeHasNoResponseLimits() {
        for (purpose in listOf(null, "", "unknown", "payment ", "PAYMENT", "voting")) {
            assertFalse(ResponseLimits.supportsPurpose(purpose))
        }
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
        assertEquals(6588, bytes.size)
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }
        assertEquals("21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b", digest)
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

    @Test fun derivedProjectionBoundsCurrentRequestMembers() {
        assertTrue(valid(projection(ResponseLimits.maximumMembers)))
        assertFalse(valid(projection(ResponseLimits.maximumMembers + 1)))
        assertFalse(valid(projection(0)))
    }

    @Test fun paymentAndVotingUseTheUnifiedResponseLimits() {
        for (review in listOf(projection(ResponseLimits.maximumMembers), IndependentAdapterCaptures.review("ordinary-send"))) {
            fun accepts(bytes: Any, frames: Any): Boolean {
                val geometry = mapOf("canonical_bytes" to bytes, "fragment_count" to frames,
                    "max_qr_side" to null, "qr_payload_bytes" to null)
                return valid(review + ("projected_response_geometry" to geometry))
            }
            // Structural ceilings are independent. Rust computes the exact fragment count.
            val bytes = ResponseLimits.maximumResponseBytes
            val frames = ResponseLimits.maximumFrames
            for (count in listOf(1, 12, 13, 22, frames)) assertTrue(accepts(bytes, count))
            for (bad in listOf<Any>(0, -1, frames + 1, frames.toDouble(), true, Long.MAX_VALUE)) {
                assertFalse(accepts(bytes, bad))
            }
            for (bad in listOf<Any>(0, -1, bytes + 1, bytes.toDouble(), true, Long.MAX_VALUE)) {
                assertFalse(accepts(bad, 22))
            }
        }
    }

    @Test fun responseGeometryRequiresExactlyTheGeneratedKeys() {
        for (root in listOf(
            IndependentAdapterCaptures.review("ordinary-send"),
            IndependentAdapterCaptures.review("batch"),
            IndependentAdapterCaptures.review("voting", "single"),
            IndependentAdapterCaptures.review("voting", "multi"),
        )) {
            assertTrue(valid(root))
            val original = root.getValue("projected_response_geometry") as Map<*, *>
            assertEquals(projectedResponseGeometryKeys, original.keys)
            for (key in projectedResponseGeometryKeys) {
                val missing = original.toMutableMap().apply { remove(key) }
                assertFalse(key, valid(root + ("projected_response_geometry" to missing)))
            }
            val extra = original.toMutableMap().apply { put("unexpected", null) }
            assertFalse(valid(root + ("projected_response_geometry" to extra)))
            for (key in listOf("max_qr_side", "qr_payload_bytes")) {
                assertFalse(key, valid(root + ("projected_response_geometry" to (original + (key to 1)))))
            }
        }
    }

    @Test fun extractsCheckedCorrelationFacts() {
        val root = projection()
        val geometry = root.getValue("projected_response_geometry") as Map<*, *>
        val facts = requireNotNull(signingRoundReviewFacts(root))
        assertEquals(root["operation_id"], facts.operationId)
        assertEquals(root["request_digest"], facts.requestDigest)
        assertEquals(2, facts.memberCount)
        assertEquals((geometry["canonical_bytes"] as Number).toInt(), facts.canonicalBytes)
        assertEquals((geometry["fragment_count"] as Number).toInt(), facts.fragmentCount)
        for (count in listOf<Any>(0, -1, 1.0, true, "2", ResponseLimits.maximumMembers + 1, 0x1_0000_0000L)) {
            assertFalse("$count", valid(projection().also { it["member_count"] = count }))
        }
        for (key in listOf("operation_id", "request_digest")) {
            assertFalse(key, valid(projection().also { it.remove(key) }))
            assertFalse(key, valid(projection().also { it[key] = 1 }))
        }
        for (key in listOf("member_count", "purpose", "projected_response_geometry")) {
            assertFalse(key, valid(projection().also { it.remove(key) }))
        }
    }

    @Test fun boundsResponseEnvelope() {
        fun geometry(bytes: Int) = mapOf("canonical_bytes" to bytes, "fragment_count" to ResponseLimits.maximumFrames, "max_qr_side" to null, "qr_payload_bytes" to null)
        assertTrue(valid(projection().also { it["projected_response_geometry"] = geometry(ResponseLimits.maximumResponseBytes) }))
        assertFalse(valid(projection().also { it["projected_response_geometry"] = geometry(ResponseLimits.maximumResponseBytes + 1) }))
    }

}
