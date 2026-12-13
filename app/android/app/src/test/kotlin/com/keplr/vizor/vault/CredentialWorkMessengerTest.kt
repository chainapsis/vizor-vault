package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.*
import org.junit.Test

class CredentialWorkMessengerTest {
    private val codec = StandardMethodCodec.INSTANCE
    private class Messenger : BinaryMessenger {
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) { this.handler = handler }
        fun receive(input: ByteBuffer): ByteArray {
            var copied: ByteArray? = null
            checkNotNull(handler).onMessage(input) { response ->
                val view = checkNotNull(response).duplicate().apply { flip() }
                copied = ByteArray(view.remaining()).also(view::get)
            }
            return checkNotNull(copied)
        }
    }
    private fun packet(method: String, arguments: Any?) = codec.encodeMethodCall(MethodCall(method, arguments)).apply { flip() }

    @Test fun startReplyCopiesTheCapabilityBeforeWipingTheNativeEncoderAndLeavesEngineInputUntouched() {
        val messenger = Messenger()
        val wrapped = CredentialWorkMessenger(messenger) { fail("Valid bounded reply must not fail") }
        var encoded: ByteBuffer? = null
        wrapped.setMessageHandler("native") { source, reply ->
            assertEquals("continueSetupFlow", codec.decodeMethodCall(checkNotNull(source)).method)
            encoded = codec.encodeSuccessEnvelope(mapOf("token" to ByteArray(32) { 7 }))
            reply.reply(encoded)
        }
        val source = packet("continueSetupFlow", mapOf("version" to 1, "id" to "1".repeat(64),
            "generation" to 1L, "revision" to 1L, "method" to "pin", "useBiometrics" to false,
            "operation" to "2".repeat(64)))
        val original = ByteArray(source.remaining()).also { source.duplicate().get(it) }
        val received = codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(source))) as Map<*, *>
        assertArrayEquals(ByteArray(32) { 7 }, received["token"] as ByteArray)
        assertTrue((0 until encoded!!.position()).all { encoded!!.get(it) == 0.toByte() })
        assertArrayEquals(original, ByteArray(source.limit()).also { source.duplicate().apply { position(0) }.get(it) })
    }

    @Test fun startEnvelopeAndDeclaredLengthsAreBoundedBeforeTheMethodChannelDecoder() {
        val messenger = Messenger()
        val wrapped = CredentialWorkMessenger(messenger) { fail("Invalid request is a typed admission refusal") }
        var decoded = 0
        wrapped.setMessageHandler("native") { _, _ -> decoded++ }
        val malformed = ByteBuffer.allocate(128).order(ByteOrder.nativeOrder()).apply {
            put(7).put(12).put("vaultInspect".toByteArray())
            put(13).put(1).put(7).put(9).put("operation".toByteArray())
            put(8).put(255.toByte()).putInt(Int.MAX_VALUE)
            flip()
        }
        val oversized = packet("vaultInspect", mapOf("version" to 2, "operation" to "1".repeat(64), "extra" to ByteArray(4096)))
        for (input in listOf(malformed, oversized)) {
            val error = assertThrows(FlutterException::class.java) { codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(input))) }
            assertEquals("invalid_argument", error.code)
            assertNull(error.message)
        }
        assertEquals(0, decoded)
    }

    @Test fun oversizeCredentialReplyFailsClosedWithoutChangingTheExistingLargeWorkProtocol() {
        val messenger = Messenger()
        var failures = 0
        val wrapped = CredentialWorkMessenger(messenger) { failures++ }
        val response = ByteArray(5000) { 7 }
        wrapped.setMessageHandler("native") { _, reply -> reply.reply(codec.encodeSuccessEnvelope(response)) }
        assertNull(codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("vaultInspect",
            mapOf("version" to 2, "operation" to "1".repeat(64)))))))
        assertEquals(1, failures)
        val ordinary = codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("nativeCall", ByteArray(5000))))) as ByteArray
        assertArrayEquals(response, ordinary)
        assertEquals(1, failures)
        assertTrue(response.all { it == 7.toByte() })
        val account = codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("readAccountReveal",
            mapOf("version" to 1, "id" to "a".repeat(64)))))) as ByteArray
        assertArrayEquals(response, account)
        assertEquals(1, failures)
    }

    @Test fun quantumSafeAddressIsABoundedCredentialStartWhoseDisplayIsReadSeparately() {
        assertTrue("revealQuantumSafeAddress" in CredentialWorkMessenger.starts)
        val messenger = Messenger()
        var failures = 0
        val wrapped = CredentialWorkMessenger(messenger) { failures++ }
        wrapped.setMessageHandler("native") { _, reply -> reply.reply(codec.encodeSuccessEnvelope(ByteArray(5000) { 7 })) }
        assertNull(codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("revealQuantumSafeAddress",
            mapOf("version" to 1, "id" to "a".repeat(64), "operation" to "1".repeat(64)))))))
        assertEquals(1, failures)
        val extra = assertThrows(FlutterException::class.java) {
            codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("revealQuantumSafeAddress",
                (1..8).associate { "k$it" to it }))))
        }
        assertEquals("invalid_argument", extra.code)
    }

    @Test fun quantumStorageAccountQrIsABoundedCredentialStartWhoseDisplayIsReadSeparately() {
        assertTrue("revealQuantumSafeAccount" in CredentialWorkMessenger.starts)
        val messenger = Messenger()
        var failures = 0
        val wrapped = CredentialWorkMessenger(messenger) { failures++ }
        wrapped.setMessageHandler("native") { _, reply -> reply.reply(codec.encodeSuccessEnvelope(ByteArray(5000) { 7 })) }
        assertNull(codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("revealQuantumSafeAccount",
            mapOf("version" to 1, "id" to "a".repeat(64), "operation" to "1".repeat(64)))))))
        assertEquals(1, failures)
        val extra = assertThrows(FlutterException::class.java) {
            codec.decodeEnvelope(ByteBuffer.wrap(messenger.receive(packet("revealQuantumSafeAccount",
                (1..8).associate { "k$it" to it }))))
        }
        assertEquals("invalid_argument", extra.code)
    }
}
