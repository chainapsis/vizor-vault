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
class OrdinarySendAdapterContractTest {
    private fun runCase(id: String, accepted: Boolean,
        packetMutation: ((ByteArray) -> ByteArray)? = null, expectedFailure: VaultFailureCode? = null,
        producerTest: String? = null, expectedStatus: Long? = null) {
        val corpus = IndependentAdapterCaptures.load("ordinary-send-review.json")
        assertTrue(corpus.getBoolean("public_fixture"))
        assertEquals(0, corpus.getJSONArray("normalized_fields").length())
        val cases = corpus.getJSONArray("cases")
        val values = (0 until cases.length()).map { cases.getJSONObject(it) }
        assertEquals(setOf("valid", "wrong_member_schema", "wrong_binding", "missing_ownership_claim",
            "conflicting_fee_flag", "oversized_geometry", "status_33"), values.map { it.getString("id") }.toSet())
        val selected = values.single { it.getString("id") == id }
        val bindingHex = corpus.getJSONObject("binding_proof").getString("review_binding")
        val binding = bindingHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val native = RoundNativeFake()
        // Model the named Rust precommit refusal, not a second native semantic validator.
        if (producerTest != null) native.hiddenStatus = 8
        binding.copyInto(native.binding)
        val body = selected.getJSONObject("review").toString().toByteArray()
        val status = selected.getInt("status")
        native.reviewPacketOverride = if (status == 0) ByteBuffer.allocate(68 + body.size)
            .putInt(0).put(native.review).put(binding).put(body).array()
            else ByteBuffer.allocate(68).putInt(status).array() // Exact JNI error shape: zero handles/binding, no JSON.
        packetMutation?.let { native.reviewPacketOverride = it(native.reviewPacketOverride!!) }
        val scheduler = RoundScheduler()
        val events = mutableListOf<Map<String, Any?>>()
        val protected = RoundProtectedFake(native)
        val adapter = roundCoordinator(scheduler, native, protected, event = events::add)
        val operation = "ab".repeat(32)
        val alias = adapter.startRound(operation).getOrThrow().handle
        assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        native.event64(); assertTrue(adapter.cameraStopped(alias))
        var result: Result<Map<String, Any?>>? = null
        adapter.acknowledgeRoundHidden(operation, alias) { result = it }
        scheduler.drain()
        val completed = requireNotNull(result)
        assertEquals(id, accepted, completed.isSuccess)
        if (accepted) {
            val shown = completed.getOrThrow()
            assertEquals(bindingHex, shown["binding"])
            // Missing output ownership is deliberately forwarded to Dart's strict member decoder.
            assertEquals(selected.getJSONObject("review").toString(), JSONObject(shown["review"] as Map<*, *>).toString())
            adapter.cancelRoundReview(operation, shown["reviewId"] as String) {}
            scheduler.drain()
        } else {
            val expected = expectedFailure ?: VaultFailureCode.NATIVE
            assertEquals(id, expected, (completed.exceptionOrNull() as VaultFailure).code)
            assertEquals(id, expectedStatus ?: if (producerTest != null) 8L else if (id == "status_33" && expectedFailure == null) 33L else null,
                (completed.exceptionOrNull() as VaultFailure).nativeStatus)
            assertTrue(events.none { it["phase"] == "reviewing" || it["phase"] == "response" })
        }
        assertEquals(0, protected.reads)
        if (producerTest == null) assertTrue(native.returnedReviewPacket!!.all { it == 0.toByte() })
        else {
            assertNull(producerTest, native.returnedReviewPacket)
            assertEquals(producerTest, 0, native.commits + native.aborts)
        }
        assertEquals(1, native.cancellations + native.aborts)
        assertEquals(if (accepted) 1 else 0, native.events.count { it == LifecycleEvent.ROUND_END })
        assertFalse(adapter.hasOwner)
        assertFalse(adapter.hasCleanupFault)
    }
    @Test fun capturedOrdinarySendPasses() = runCase("valid", true)
    @Test fun wrongMemberSchemaIsRejected() = runCase("wrong_member_schema", false,
        producerTest = "producer_row_05_payment_schema_booleans")
    @Test fun missingOwnershipClaimIsForwardedForDartToReject() = runCase("missing_ownership_claim", true)
    @Test fun conflictingFeeFlagIsRejected() = runCase("conflicting_fee_flag", false,
        producerTest = "producer_row_09_payment_fee_warning")
    @Test fun responseGeometryBoundsAreLeftWithRust() = runCase("oversized_geometry", true)
    @Test fun status33KeepsItsRefusalAndNeverPublishesReview() = runCase("status_33", false)
    @Test fun refusalWithNonzeroBindingIsMalformed() = runCase("status_33", false,
        packetMutation = { it.also { bytes -> bytes[36] = 1 } }, expectedFailure = VaultFailureCode.NATIVE)
    @Test fun refusalWithTrailingPayloadIsMalformed() = runCase("status_33", false,
        packetMutation = { it + byteArrayOf(0) }, expectedFailure = VaultFailureCode.NATIVE)
    @Test fun successWithoutReviewIsMalformed() = runCase("valid", false,
        packetMutation = { it.copyOf(68) }, expectedFailure = VaultFailureCode.NATIVE)

    // A prepared-review refusal follows the Rust roundReviewFailure site: the same
    // outcome as iOS, never a published review and never a cleanup fault.
    private fun preparedReviewRefusal(status: Int, code: VaultFailureCode, nativeStatus: Long? = null) =
        runCase("status_33", false,
            packetMutation = { it.also { bytes -> ByteBuffer.wrap(bytes).putInt(status) } },
            expectedFailure = code, expectedStatus = nativeStatus)

    @Test fun status4ReportsBusy() = preparedReviewRefusal(4, VaultFailureCode.BUSY)
    @Test fun status5ReportsExpired() = preparedReviewRefusal(5, VaultFailureCode.EXPIRED)
    @Test fun status9ReportsStorageWithoutCleanupFault() = preparedReviewRefusal(9, VaultFailureCode.STORAGE)
    @Test fun status11KeepsItsNetworkRefusal() = preparedReviewRefusal(11, VaultFailureCode.NATIVE, 11L)
    @Test fun status13KeepsItsResourceRefusal() = preparedReviewRefusal(13, VaultFailureCode.NATIVE, 13L)
    @Test fun status32KeepsParentNativeFailure() = preparedReviewRefusal(32, VaultFailureCode.NATIVE)
    @Test fun retiredStatus34MapsToNative() = preparedReviewRefusal(34, VaultFailureCode.NATIVE)

    // The develop registry also requires this test ID. Exercise the retired
    // status contract under both names without restoring the old refusal.
    @Test fun status34KeepsItsMultipleRecipientRefusal() = retiredStatus34MapsToNative()
}
