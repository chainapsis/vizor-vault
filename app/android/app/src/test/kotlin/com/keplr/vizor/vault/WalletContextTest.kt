package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class WalletContextTest {
    @Test fun nativeSigningOutcomesTransferTheSameContextToTheirValidatedOwner() {
        val id = "ab".repeat(32); val replacement = "cd".repeat(32)
        val context = WalletContext(AndroidPassphraseContextKind.PASSPHRASE, 2uL)
        for ((outcome, phase, owner) in listOf(Triple("reviewed", "reviewing", id),
            Triple("replaced", "reviewing", replacement), Triple("replay", "response", id))) {
            var binding = id to context
            val result = object : MethodChannel.Result {
                override fun success(value: Any?) {}
                override fun error(code: String, message: String?, details: Any?) { fail(code) }
                override fun notImplemented() { fail() }
            }
            val reply = mapOf("version" to 1, "id" to id, "ownerId" to owner, "outcome" to outcome, "phase" to phase)
            WalletContextRead(context) { context }.wrap(result) { value ->
                WalletContextRead.successorOwner(binding.first, value)?.let { binding = it to context }
            }.success(reply)
            assertEquals(owner to context, binding)
            for (invalid in listOf(reply + ("id" to replacement), reply + ("ownerId" to "0".repeat(64)),
                reply + ("phase" to "scanning"), reply + ("outcome" to "unknown"))) {
                assertNull(WalletContextRead.successorOwner(id, invalid))
            }
        }
    }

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

    @Test fun completedReadCannotPublishAcrossKindOrGenerationChange() {
        val hidden = WalletContext(AndroidPassphraseContextKind.PASSPHRASE, 2uL)
        for (changed in listOf(WalletContext(AndroidPassphraseContextKind.BASE, 3uL),
            hidden.copy(generation = 4uL), null)) {
            var current: WalletContext? = hidden
            var delivered: Any? = null
            var error: String? = null
            var publications = 0
            val read = WalletContextRead(hidden) { current }
            val reply = read.wrap(object : MethodChannel.Result {
                override fun success(result: Any?) { delivered = result }
                override fun error(code: String, message: String?, details: Any?) { error = code }
                override fun notImplemented() { fail() }
            }) { publications++ }
            current = changed
            reply.success(mapOf("version" to 1))
            assertEquals("vault_context_changed", error)
            assertNull(delivered)
            assertEquals(0, publications)
        }
    }

    @Test fun currentReadNamesTheNativeProducerWithoutReplacingItsPurposeFields() {
        val hidden = WalletContext(AndroidPassphraseContextKind.PASSPHRASE, 2uL)
        var delivered: Any? = null
        val result = object : MethodChannel.Result {
            override fun success(result: Any?) { delivered = result }
            override fun error(code: String, message: String?, details: Any?) { fail(code) }
            override fun notImplemented() { fail() }
        }
        WalletContextRead(hidden) { hidden }.wrap(result).success(mapOf("version" to 1, "status" to "ready"))
        assertEquals(mapOf("version" to 1, "status" to "ready", "context" to hidden.fields()), delivered)
    }
}
