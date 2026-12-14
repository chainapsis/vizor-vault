package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [NetworkChannelNativeBridge::class])
class SigningRoundAuthorityContractTest {
    @Before fun selectPublicVotingNetwork() {
        // Reuse the existing JNI query shadow; production still validates each voting member.
        NetworkChannelNativeBridge.__staticInitializer__()
        assertEquals(VaultNetwork.MAINNET, VaultNetwork.selected())
    }

    private data class PublicReview(val name: String, val review: JSONObject, val binding: ByteArray)

    private fun reviews(): List<PublicReview> = listOf("ordinary-send", "batch", "voting", "pq").flatMap { name ->
        val root = JSONObject(javaClass.getResourceAsStream("/$name-review.json")!!.use {
            it.readBytes().toString(Charsets.UTF_8)
        })
        assertTrue(root.getBoolean("public_fixture"))
        assertEquals(0, root.getJSONArray("normalized_fields").length())
        val families = root.optJSONArray("families")?.let { values ->
            (0 until values.length()).map(values::getJSONObject)
        } ?: listOf(root)
        families.map { family ->
            val cases = family.getJSONArray("cases")
            val valid = (0 until cases.length()).map(cases::getJSONObject).single { it.getString("id") == "valid" }
            val binding = family.getJSONObject("binding_proof").getString("review_binding")
                .chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            PublicReview("$name/${family.optString("family", "single")}", valid.getJSONObject("review"), binding)
        }
    }

    @Test fun foreignReviewCapabilityAndBindingCannotPublishAnyFamily() {
        for (family in reviews()) for (fault in listOf("capability", "binding")) {
            val native = RoundNativeFake()
            family.binding.copyInto(native.binding)
            val body = family.review.toString().toByteArray()
            val returned = if (fault == "capability") native.terminal else native.review
            val binding = family.binding.copyOf().also { if (fault == "binding") it[0] = (it[0].toInt() xor 1).toByte() }
            native.reviewPacketOverride = ByteBuffer.allocate(68 + body.size)
                .putInt(0).put(returned).put(binding).put(body).array()
            val scheduler = RoundScheduler()
            val protected = RoundProtectedFake(native)
            val events = mutableListOf<Map<String, Any?>>()
            val adapter = AndroidSigningRoundAdapter(scheduler, native, protected, { true }, { true }, {}, events::add)
            val id = "ab".repeat(32)
            val alias = adapter.start(id).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            var result: Result<Map<String, Any?>>? = null
            adapter.acknowledgeHidden(id, alias) { result = it }
            scheduler.drain()
            assertEquals("${family.name}:$fault", VaultFailureCode.NATIVE, (result!!.exceptionOrNull() as VaultFailure).code)
            assertEquals(0, native.approvals + protected.reads + native.displays)
            assertTrue(events.none { it["phase"] == "reviewing" || it["phase"] == "response" })
            assertTrue(native.returnedReviewPacket!!.all { it == 0.toByte() })
            assertEquals(1, native.cancellations + native.aborts)
            assertArrayEquals("${family.name}:$fault cleanup candidate", native.candidate, native.abortedCandidates.single())
            assertTrue(native.cancelledRounds.isEmpty())
            assertFalse(adapter.hasOwner)
            assertFalse(adapter.hasCleanupFault)
        }
    }

    @Test fun foreignApprovalAuthorityDoesNotConsumeAnyFamilyReview() {
        for (family in reviews()) {
            val native = RoundNativeFake()
            family.binding.copyInto(native.binding)
            val body = family.review.toString().toByteArray()
            native.reviewPacketOverride = ByteBuffer.allocate(68 + body.size)
                .putInt(0).put(native.review).put(family.binding).put(body).array()
            val scheduler = RoundScheduler()
            val protected = RoundProtectedFake(native)
            val adapter = AndroidSigningRoundAdapter(scheduler, native, protected, { true }, { true }, {}, {})
            val id = "ab".repeat(32)
            val alias = adapter.start(id).getOrThrow().handle
            assertTrue(adapter.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(adapter.cameraStopped(alias))
            var ready: Result<Map<String, Any?>>? = null
            adapter.acknowledgeHidden(id, alias) { ready = it }
            scheduler.drain()
            val reviewed = ready!!.getOrThrow()
            assertEquals(family.review.toString(), JSONObject(reviewed["review"] as Map<*, *>).toString())
            val reviewId = reviewed["reviewId"] as String
            val binding = reviewed["binding"] as String
            for ((owner, review, observed) in listOf(
                Triple("12".repeat(32), reviewId, binding),
                Triple(id, "34".repeat(32), binding),
                Triple(id, reviewId, (if (binding[0] == '0') "1" else "0") + binding.substring(1)),
            )) {
                var rejected: Result<Map<String, Any?>>? = null
                adapter.finish(owner, review, observed) { rejected = it }
                assertEquals(family.name, VaultFailureCode.CANCELLED, (rejected!!.exceptionOrNull() as VaultFailure).code)
                assertTrue(adapter.hasOwner)
                assertEquals(0, native.approvals + protected.reads + native.displays)
                assertTrue(native.cancelledScans.isEmpty())
                assertTrue(native.cancelledRounds.isEmpty())
            }
            var closed = false
            adapter.terminate(id) { closed = it.isSuccess }
            scheduler.drain()
            assertTrue(closed)
            assertTrue(native.cancelledScans.isEmpty())
            assertArrayEquals("${family.name} cleanup round", native.terminal, native.cancelledRounds.single())
            assertFalse(adapter.hasOwner)
            assertFalse(adapter.hasCleanupFault)
        }
    }
}
