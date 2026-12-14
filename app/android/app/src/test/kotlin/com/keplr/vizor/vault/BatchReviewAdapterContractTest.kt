package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class BatchReviewAdapterContractTest {
    private fun runCase(id: String, accepted: Boolean, producerTest: String? = null) {
        val corpus = IndependentAdapterCaptures.load("batch-review.json")
        assertTrue(corpus.getBoolean("public_fixture"))
        assertEquals(0, corpus.getJSONArray("normalized_fields").length())
        val cases = corpus.getJSONArray("cases")
        val values = (0 until cases.length()).map { cases.getJSONObject(it) }
        assertEquals(9, values.size)
        assertEquals(setOf("valid", "wrong_member_schema", "wrong_binding", "member_count", "member_order",
            "request_digest_mismatch", "account_commitment_mismatch", "conflicting_fee_flag",
            "oversized_geometry"), values.map { it.getString("id") }.toSet())
        val selected = values.single { it.getString("id") == id }
        val proof = corpus.getJSONObject("binding_proof")
        val bindingHex = proof.getString("review_binding")
        val binding = bindingHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        assertNotEquals(corpus.getJSONObject("predecessor_review").getString("operation_id"),
            proof.getString("operation_id"))
        assertEquals(2, proof.getInt("member_count"))
        val native = RoundNativeFake()
        // The named real producer test supplies rejection proof; this fake tests its native delivery.
        if (producerTest != null) native.hiddenStatus = 8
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
            // Request digest meaning belongs to Rust; native forwards the exact structurally valid JSON.
            assertEquals(selected.getJSONObject("review").toString(), JSONObject(shown["review"] as Map<*, *>).toString())
            adapter.terminate(operation) {}
            scheduler.drain()
            assertEquals(1, native.terminals)
        } else {
            assertEquals(id, VaultFailureCode.NATIVE, (completed.exceptionOrNull() as VaultFailure).code)
            if (producerTest != null) assertEquals(8L, (completed.exceptionOrNull() as VaultFailure).nativeStatus)
            assertEquals(1, native.cancellations + native.aborts)
            assertTrue(events.none { it["phase"] == "reviewing" || it["phase"] == "response" })
        }
        assertEquals(0, protected.reads)
        if (producerTest == null) assertTrue(native.returnedReviewPacket!!.all { it == 0.toByte() })
        else {
            assertNull(producerTest, native.returnedReviewPacket)
            assertEquals(producerTest, 0, native.commits + native.aborts)
        }
        assertFalse(adapter.hasOwner)
        assertFalse(adapter.hasCleanupFault)
    }

    @Test fun status26KeepsTheExistingShortPacketFailure() {
        // A synthetic transport fault. No current producer capture emits this status.
        val native = RoundNativeFake().apply {
            reviewPacketOverride = ByteBuffer.allocate(68).putInt(26).array()
        }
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
        val failure = requireNotNull(result).exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.NATIVE, failure.code)
        assertNull(failure.nativeStatus)
        assertTrue(requireNotNull(native.returnedReviewPacket).all { it == 0.toByte() })
        assertArrayEquals(native.candidate, native.abortedCandidates.single())
        assertEquals(0, native.commits + native.approvals + protected.reads + native.displays)
        assertTrue(events.none { it["phase"] == "reviewing" || it["phase"] == "response" })
        assertFalse(adapter.hasOwner)
        assertFalse(adapter.hasCleanupFault)
    }

    @Test fun actualIndependentTwoMemberRequestPasses() = runCase("valid", true)
    @Test fun wrongMemberSchemaIsRejected() = runCase("wrong_member_schema", false, "producer_row_05_payment_schema_booleans")
    @Test fun wrongBindingIsRejected() = runCase("wrong_binding", false)
    @Test fun changedMemberCountIsRejected() = runCase("member_count", false, "producer_row_03_payment_member_ordinals")
    @Test fun changedMemberOrderIsRejected() = runCase("member_order", false, "producer_row_03_payment_member_ordinals")
    @Test fun requestDigestSemanticsAreLeftWithRust() = runCase("request_digest_mismatch", true)
    @Test fun accountCommitmentMustMatchEveryMember() = runCase("account_commitment_mismatch", false)
    @Test fun conflictingFeeFlagIsRejected() = runCase("conflicting_fee_flag", false, "producer_row_09_payment_fee_warning")
    @Test fun oversizedGeometryIsRejected() = runCase("oversized_geometry", false)
}
