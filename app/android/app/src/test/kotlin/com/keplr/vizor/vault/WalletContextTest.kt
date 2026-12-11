package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class WalletContextTest {
    @Test fun signingContextFitsTheExistingFlatCredentialWireBound() {
        val id = "ab".repeat(32)
        val fields = mapOf("version" to 1, "id" to id, "reviewId" to id, "binding" to id,
            "operation" to id, "contextKind" to "passphrase", "contextGeneration" to "18446744073709551615")
        assertEquals(7, fields.size)
        val packet = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("finishSharedSpend", fields)).apply { flip() }
        assertTrue(CredentialCodecBounds.methodCall(packet, maxKeys = 7))
        val nested = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("finishSharedSpend",
            fields + ("contextGeneration" to mapOf("generation" to "1")))).apply { flip() }
        assertFalse(CredentialCodecBounds.methodCall(nested, maxKeys = 7))
    }

    @Test fun statusIncludesTheExactGenerationAndErasesItsPacket() {
        for (kind in 1..2) {
            val packet = ByteBuffer.allocate(16).putInt(0).putInt(kind).putLong(-1L).array()
            val value = WalletContext.consume(packet)!!
            assertEquals(if (kind == 1) "base" else "passphrase", value.fields()["kind"])
            assertEquals("18446744073709551615", value.fields()["generation"])
            assertTrue(packet.all { it == 0.toByte() })
        }
        for (packet in listOf(ByteArray(8), ByteBuffer.allocate(16).putInt(0).putInt(1).putLong(0).array(),
            ByteBuffer.allocate(16).putInt(4).putInt(1).putLong(2).array())) {
            assertTrue(runCatching { WalletContext.consume(packet) }.isFailure)
            assertTrue(packet.all { it == 0.toByte() })
        }
    }


    @Test fun oneRustContextDecisionHasAClosedFixedLayoutAndExplicitRejections() {
        fun result(status: Int = 0, required: Int = 1, kind: Int = 2, reserved: Int = 0, generation: Long = -1L) =
            ByteBuffer.allocate(24).putInt(status).putInt(required).putInt(kind).putInt(reserved).putLong(generation).array()
        val checked = SessionContextCheck.decode(result())!!
        assertTrue(checked.required)
        assertEquals("18446744073709551615", checked.fields["generation"])
        assertEquals("passphrase", checked.fields["kind"])
        assertFalse(SessionContextCheck.decode(result(required = 0, kind = 0, generation = 0))!!.required)
        val stale = SessionContextCheck.decode(result(status = 15, kind = 0, generation = 0))!!
        assertEquals(15, stale.status)
        for (packet in listOf(ByteArray(23), result(required = 2), result(reserved = 1),
            result(generation = 0), result(status = 9), result(status = 12, kind = 0, generation = 0)))
            assertNull(SessionContextCheck.decode(packet))
    }

    @Test fun metadataForwardsOnlyBoundedRoutingScalarsWithoutPrivatePayloads() {
        val id = "ab".repeat(32)
        val metadata = sessionContextMetadata("acknowledgeSigningScanHidden",
            mapOf("id" to id, "contextKind" to "passphrase", "contextGeneration" to "7",
                "primary" to byteArrayOf(1, 2), "privatePayload" to "not forwarded"),
            mapOf("version" to 1, "id" to id, "ownerId" to "cd".repeat(32),
                "phase" to "reviewing", "outcome" to "replaced", "display" to byteArrayOf(3)))
        val fields = JSONObject(metadata.toString(Charsets.UTF_8))
        assertEquals(setOf("method", "id", "contextKind", "contextGeneration", "reply"), fields.keys().asSequence().toSet())
        assertEquals(setOf("version", "id", "ownerId", "phase", "outcome"), fields.getJSONObject("reply").keys().asSequence().toSet())
        val public = JSONObject(sessionContextMetadata("vaultInventory",
            mapOf("id" to "x".repeat(129), "contextKind" to "é")).toString(Charsets.UTF_8))
        assertEquals(setOf("method"), public.keys().asSequence().toSet())
        assertTrue(runCatching { sessionContextMetadata("x".repeat(129), null) }.isFailure)
    }

    @Test fun snapshotCarriesRustRevisionAndExactContextRatherThanAnEventEpoch() {
        val packet = ByteBuffer.allocate(40).putInt(0).putInt(2).putInt(2).putInt(0)
            .putLong(Long.MAX_VALUE).putLong(-1).putInt(2).putInt(0).array()
        val fields = SessionSnapshot.decode(packet)!!.fields()
        assertEquals(setOf("version", "revision", "selection", "hidden", "context", "fault", "lockFailed", "addition"), fields.keys)
        assertEquals(Long.MAX_VALUE.toString(), fields["revision"])
        assertEquals(mapOf("kind" to "passphrase", "generation" to "18446744073709551615"), fields["context"])
        for ((offset, value) in listOf(0 to 9, 4 to 0, 8 to 4, 12 to 2, 32 to 3, 36 to 4))
            assertNull(SessionSnapshot.decode(packet.copyOf().also { ByteBuffer.wrap(it).putInt(offset, value) }))
        assertNull(SessionSnapshot.decode(packet.copyOf().also { ByteBuffer.wrap(it).putLong(16, 0) }))
    }
}
