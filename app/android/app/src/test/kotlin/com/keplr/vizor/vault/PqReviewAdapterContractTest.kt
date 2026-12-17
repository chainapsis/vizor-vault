package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The Rust PQ review captures, including transparent coins paying another wallet's Quantum-Safe address. */
internal val PQ_REVIEW_FAMILIES = listOf("send", "move_in", "move_out", "shielding", "transparent_send", "transparent_mixed_send")

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [IndependentPqNetworkBridge::class])
class PqReviewAdapterContractTest {
    private fun runCase(id: String) {
        val corpus = IndependentAdapterCaptures.load("pq-review.json")
        assertTrue(corpus.getBoolean("public_fixture"))
        assertEquals(0, corpus.getJSONArray("normalized_fields").length())
        val families = corpus.getJSONArray("families")
        assertEquals(PQ_REVIEW_FAMILIES, (0 until families.length()).map { families.getJSONObject(it).getString("family") })
        for (familyIndex in 0 until families.length()) {
            val family = families.getJSONObject(familyIndex)
            val cases = family.getJSONArray("cases")
            val values = (0 until cases.length()).map { cases.getJSONObject(it) }
            val hasOwnPayment = family.getString("family") in setOf("send", "move_in", "transparent_mixed_send")
            val expectedIds = setOf("valid", "wrong_schema", "wrong_binding", "unknown_content_field", "member_count",
                "obsolete_role", "unknown_output_field", "total_leaving_conflict", "headline_conflict", "wrong_fee_type",
                "oversized_outputs", "oversized_geometry", "status_32", "status_33") +
                if (hasOwnPayment) setOf("own_role_conflict") else emptySet()
            assertEquals(expectedIds, values.map { it.getString("id") }.toSet())
            assertEquals(expectedIds.size, values.size)
            if (id == "own_role_conflict" && !hasOwnPayment) continue
            // PQ projection semantics remain with Rust; Kotlin forwards bounded envelope content.
            val accepted = id in setOf("valid", "obsolete_role", "unknown_output_field", "total_leaving_conflict",
                "headline_conflict", "own_role_conflict", "wrong_fee_type", "oversized_outputs")
            val selected = values.single { it.getString("id") == id }
            val proof = family.getJSONObject("binding_proof")
            assertEquals(1, proof.getInt("review_hash_version"))
            val bindingHex = proof.getString("review_binding")
            val binding = bindingHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            val native = RoundNativeFake().apply { network = 2 }
            binding.copyInto(native.binding)
            val body = selected.getJSONObject("review").toString().toByteArray()
            val status = selected.getInt("status")
            native.reviewPacketOverride = if (status == 0) ByteBuffer.allocate(68 + body.size)
                .putInt(0).put(native.review).put(binding).put(body).array()
                else ByteBuffer.allocate(68).putInt(status).array()
            val scheduler = RoundScheduler()
            val events = mutableListOf<Map<String, Any?>>()
            val protected = RoundProtectedFake(native)
            val adapter = AndroidSigningRoundAdapter(scheduler, native, protected, { true }, { true }, {}, events::add)
            val operation = "ab".repeat(32)
            val alias = adapter.start(operation).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            var result: Result<Map<String, Any?>>? = null
            adapter.acknowledgeHidden(operation, alias) { result = it }
            scheduler.drain()
            val completed = requireNotNull(result)
            assertEquals(id, accepted, completed.isSuccess)
            if (accepted) {
                val shown = completed.getOrThrow()
                assertEquals(bindingHex, shown["binding"])
                // Forward the actual Rust projection unchanged.
                assertEquals(selected.getJSONObject("review").toString(), JSONObject(shown["review"] as Map<*, *>).toString())
                adapter.terminate(operation) {}
                scheduler.drain()
                assertEquals(1, native.terminals)
            } else {
                val failure = completed.exceptionOrNull() as VaultFailure
                assertEquals(id, VaultFailureCode.NATIVE, failure.code)
                assertEquals(id, if (id == "status_33") 33L else null, failure.nativeStatus)
                if (id == "status_33") assertEquals(mapOf("nativeStatus" to 33L), failure.signingErrorResult())
                assertEquals(1, native.cancellations + native.aborts)
                assertTrue(events.none { it["phase"] == "reviewing" || it["phase"] == "response" })
            }
            assertEquals(0, protected.reads)
            assertTrue(native.returnedReviewPacket!!.all { it == 0.toByte() })
            assertFalse(adapter.hasOwner)
            assertFalse(adapter.hasCleanupFault)
        }
    }

    @Test fun pqUsesItsOwnResponseLimits() {
        val cases = IndependentAdapterCaptures.load("pq-review.json")
            .getJSONArray("families").getJSONObject(0).getJSONArray("cases")
        val source = (0 until cases.length()).map { cases.getJSONObject(it) }
            .single { it.getString("id") == "valid" }.getJSONObject("review")
        val review = source.keys().asSequence().associateWith { source.get(it) }
        val content = source.getJSONObject("content")
        val fields = content.keys().asSequence().associateWith { content.get(it) }
        fun accepts(bytes: Int, frames: Int): Boolean {
            val geometry = mapOf("canonical_bytes" to bytes, "fragment_count" to frames,
                "max_qr_side" to null, "qr_payload_bytes" to null)
            return validSigningRoundReview(review + ("content" to fields) +
                ("projected_response_geometry" to geometry), source.getString("review_binding")) { "testnet" }
        }
        val bytes = ResponseLimits.pqResponseBytes
        val frames = ResponseLimits.pqResponseFrames
        assertTrue(accepts(bytes, frames))
        assertFalse(accepts(bytes + 1, frames))
        assertFalse(accepts(bytes, frames + 1))
        assertFalse(accepts(0, 1))
        assertFalse(accepts(1, 0))
    }

    @Test fun actualFourActionCapturesPass() = runCase("valid")
    @Test fun wrongSchemaIsRejected() = runCase("wrong_schema")
    @Test fun wrongBindingIsRejected() = runCase("wrong_binding")
    @Test fun unknownContentFieldIsRejected() = runCase("unknown_content_field")
    @Test fun wrongSingleMemberCountIsRejected() = runCase("member_count")
    @Test fun obsoleteRoleIsForwardedForDartToReject() = runCase("obsolete_role")
    @Test fun unknownOutputFieldIsForwardedForDartToReject() = runCase("unknown_output_field")
    @Test fun totalMeaningRemainsWithRust() = runCase("total_leaving_conflict")
    @Test fun headlineMeaningRemainsWithRust() = runCase("headline_conflict")
    @Test fun ownRoleMeaningRemainsWithRust() = runCase("own_role_conflict")
    @Test fun feeTypeIsForwardedForDartToReject() = runCase("wrong_fee_type")
    @Test fun outputCountIsForwardedForDartToReject() = runCase("oversized_outputs")
    @Test fun oversizedGeometryIsRejected() = runCase("oversized_geometry")
    // Retired status 32 remains a generic native failure with no typed nativeStatus.
    @Test fun status32KeepsItsExistingNativeFailure() = runCase("status_32")
    @Test fun status33KeepsItsExistingTypedRefusal() = runCase("status_33")
}
