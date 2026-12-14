package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.Before
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [NetworkChannelNativeBridge::class])
class VotingReviewAdapterContractTest {
    @Before fun selectThePublicMainnetFixtureNetwork() {
        // Shadow only the JNI network query; the production validator still compares every member.
        NetworkChannelNativeBridge.__staticInitializer__()
        assertEquals(VaultNetwork.MAINNET, VaultNetwork.selected())
    }

    private fun runCase(id: String, accepted: Boolean, producerTest: String? = null) {
        val corpus = JSONObject(javaClass.getResourceAsStream("/voting-review.json")!!.use {
            it.readBytes().toString(Charsets.UTF_8)
        })
        assertTrue(corpus.getBoolean("public_fixture"))
        assertEquals(0, corpus.getJSONArray("normalized_fields").length())
        val families = corpus.getJSONArray("families")
        assertEquals(listOf("single", "multi"), (0 until families.length()).map { families.getJSONObject(it).getString("family") })
        for (familyIndex in 0 until families.length()) {
            val family = families.getJSONObject(familyIndex)
            val cases = family.getJSONArray("cases")
            val values = (0 until cases.length()).map { cases.getJSONObject(it) }
            val expectedIds = setOf("valid", "wrong_member_schema", "wrong_binding", "member_count", "round_context_conflict",
                "snapshot_conflict", "hotkey_conflict", "raw_total_conflict", "delegated_total_conflict",
                "oversized_geometry", "status_30") + if (familyIndex == 1) setOf("member_order") else emptySet()
            assertEquals(expectedIds, values.map { it.getString("id") }.toSet())
            assertEquals(expectedIds.size, values.size)
            if (id == "member_order" && familyIndex == 0) continue
            val selected = values.single { it.getString("id") == id }
            val proof = family.getJSONObject("binding_proof")
            val bindingHex = proof.getString("review_binding")
            val binding = bindingHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
            val native = RoundNativeFake()
            // Producer rejection is proved in Rust; exercise the same refusal before native decode.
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
                // Forward the actual Rust projection unchanged.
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
    }

    @Test fun actualSingleAndMultiVotingPass() = runCase("valid", true)
    @Test fun wrongMemberSchemaIsRejected() = runCase("wrong_member_schema", false)
    @Test fun wrongBindingIsRejected() = runCase("wrong_binding", false)
    @Test fun changedMemberCountIsRejected() = runCase("member_count", false, "producer_row_03_voting_member_ordinals")
    @Test fun changedMultiMemberOrderIsRejected() = runCase("member_order", false, "producer_row_03_voting_member_ordinals")
    @Test fun conflictingRoundContextIsRejected() = runCase("round_context_conflict", false)
    @Test fun conflictingSnapshotIsRejected() = runCase("snapshot_conflict", false)
    @Test fun conflictingHotkeyIsRejected() = runCase("hotkey_conflict", false)
    @Test fun conflictingRawTotalIsRejected() = runCase("raw_total_conflict", false)
    @Test fun conflictingDelegatedTotalIsRejected() = runCase("delegated_total_conflict", false)
    @Test fun oversizedGeometryIsRejected() = runCase("oversized_geometry", false)
    @Test fun status30KeepsTheExistingShortPacketFailure() = runCase("status_30", false)
}
