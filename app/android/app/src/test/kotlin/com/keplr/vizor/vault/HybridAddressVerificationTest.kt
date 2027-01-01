package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class HybridAddressVerificationTest {
    private val owned = JSONObject(File("../../../fixtures/native-vault/hybrid-receive-addresses.json").readText())
        .getString("testnet")

    private fun hybridPacket(address: String, verdict: Int, state: Int, keys: Int) = addressVerificationPacket(
        address = address.encodeToByteArray(), verdict = verdict, orchardState = state,
        receiverMask = 0x40, orchardKeys = keys,
    ).also {
        assertEquals(2680, it.size)
        assertEquals(2626, ByteBuffer.wrap(it).getInt(48))
    }

    @Test fun ownedAndForeignPacketsPreserveTheFullTestnetAddressAndKeyEvidence() {
        val foreign = JSONObject(File("../../../fixtures/app/nu9/hybrid_payment.json").readText())
            .getJSONObject("content").getJSONObject("payment").getString("address")
        fun checkPacket(bytes: ByteArray, address: String, verdict: String, keys: String) {
            VaultAddressVerification.parse(bytes).use { result ->
                bytes.fill(0)
                val fields = result.presentation("ab".repeat(32))
                assertEquals(address, fields["address"])
                assertEquals(0x40, fields["receiverMask"])
                assertEquals(verdict, fields["verdict"])
                assertEquals(verdict, fields["orchardState"])
                assertEquals(keys, fields["orchardKeys"])
            }
        }
        checkPacket(hybridPacket(owned, 1, 1, 2), owned, "ownedReceive", "switched")
        checkPacket(hybridPacket(foreign, 4, 3, 0), foreign, "foreign", "absent")
    }

    @Test fun scanSessionRepliesWithVersionThreeAndAllHybridFields() {
        val activity = testMainActivityController().get()
        val scheduler = RoundScheduler()
        val work = TestPrivateWork()
        val flow = TestAddressFlow(work).apply { packet = hybridPacket(owned, 1, 1, 2) }
        val id = "cd".repeat(32)
        AndroidVaultStorageGate().reserveOwner().use { root ->
            checkNotNull(PrivateWorkEffects { work }.bind(PrivateWorkCode.ADDRESS_SCAN, root, { it() }, {}, {}))
            val scans = AndroidVaultAddressScan(scheduler, flow, { true }, {}, {}, work, { root })
            flow.scans = scans
            ReflectionHelpers.setField(activity, "addressScans\$delegate", lazyOf(scans))
            flow.adopt()
            val handle = scans.adoptCandidate(id).getOrThrow().handle
            val replies = mutableListOf<Any?>()
            val reply = object : MethodChannel.Result {
                override fun success(result: Any?) { replies.add(result) }
                override fun error(code: String, message: String?, details: Any?) { throw AssertionError(code) }
                override fun notImplemented() { throw AssertionError("Unexpected method") }
            }
            assertTrue(activity.scanSession.handle(
                MethodCall("verifyVaultAddress", mapOf("version" to 1, "id" to id)), reply,
            ))
            scheduler.drain()
            val body = replies.single() as Map<*, *>
            assertEquals(3, body["version"])
            assertEquals(id, body["id"])
            val fields = body["verification"] as Map<*, *>
            assertEquals(14, fields.size)
            assertEquals(handle, fields["handle"])
            assertEquals(owned, fields["address"])
            assertEquals("switched", fields["orchardKeys"])
            assertEquals(0x40, fields["receiverMask"])
            scans.cancel(id, userCancelled = true)
            scans.acknowledgeHidden(id) { assertTrue(it.getOrThrow()) }
        }
    }
}
