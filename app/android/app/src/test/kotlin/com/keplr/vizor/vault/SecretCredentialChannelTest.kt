package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.*
import org.junit.Test

class SecretCredentialChannelTest {
    private val codec = StandardMethodCodec.INSTANCE
    private val identity = SecretCredentialIdentity(1, 2, 3)
    private fun call(method: String, fields: Any?): ByteBuffer =
        codec.encodeMethodCall(MethodCall(method, fields)).apply { flip() }

    private class Messenger : BinaryMessenger {
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        var sent: ByteBuffer? = null
        var pending: BinaryMessenger.BinaryReply? = null
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            assertEquals(SecretCredentialProtocol.channel, channel)
            sent = message
            pending = callback
        }
        override fun setMessageHandler(channel: String, value: BinaryMessenger.BinaryMessageHandler?) {
            assertEquals(SecretCredentialProtocol.channel, channel)
            handler = value
        }
        fun receive(packet: ByteBuffer): ByteArray {
            var response: ByteArray? = null
            checkNotNull(handler).onMessage(packet) { encoded ->
                val bytes = checkNotNull(encoded).duplicate().apply { flip() }
                response = ByteArray(bytes.remaining()).also(bytes::get)
            }
            return checkNotNull(response)
        }
    }

    private class Endpoint : SecretCredentialEndpoint {
        val requests = mutableListOf<SecretCredentialRequest>()
        var failed = 0
        var detached = 0
        var receive: ((SecretCredentialRequest) -> SecretCredentialDispatch)? = null
        override fun receive(request: SecretCredentialRequest): SecretCredentialDispatch {
            requests += request
            return receive?.invoke(request) ?: SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED)
        }
        override fun engineDetached() { detached++ }
        override fun transportFailed() { failed++ }
    }

    @Test fun actualCodecRequestsPassWithoutConsumingEngineOwnedBuffer() {
        val packet = call("submitCredential", identity.fields() + mapOf(
            "primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null))
        val original = ByteArray(packet.remaining()).also { packet.duplicate().get(it) }
        assertTrue(SecretCredentialCodecBounds.methodCall(packet))
        assertEquals(0, packet.position())
        val messenger = Messenger()
        val endpoint = Endpoint()
        SecretCredentialChannel(messenger, endpoint) { it() }
        assertArrayEquals(SecretCredentialStatus.ACCEPTED.envelope(), messenger.receive(packet))
        val decoded = endpoint.requests.single() as SecretCredentialRequest.Submit
        assertTrue(decoded.primary.all { it == 0.toByte() })
        assertArrayEquals(original, ByteArray(packet.limit()).also { packet.duplicate().apply { rewind() }.get(it) })
    }

    @Test fun rejectsUnboundedNestedDuplicateAndTrailingValuesBeforeEndpoint() {
        val prefix = call("submitCredential", identity.fields() + mapOf("primary" to ByteArray(65), "confirmation" to null))
        val nested = call("attach", mapOf("version" to mapOf("nested" to 1)))
        val trailing = call("attach", mapOf("version" to 1)).let { encoded ->
            ByteBuffer.allocate(encoded.remaining() + 1).put(encoded).put(0).apply { flip() }
        }
        val duplicate = ByteBuffer.allocate(100).order(ByteOrder.nativeOrder()).apply {
            // method = attach; map has the same version key twice.
            put(7).put(6).put("attach".toByteArray()).put(13).put(2)
            repeat(2) { put(7).put(7).put("version".toByteArray()).put(3).putInt(1) }
            flip()
        }
        val hugeDeclaredString = ByteBuffer.allocate(6).order(ByteOrder.nativeOrder()).apply {
            put(7).put(255.toByte()).putInt(Int.MAX_VALUE); flip()
        }
        val messenger = Messenger()
        val endpoint = Endpoint()
        SecretCredentialChannel(messenger, endpoint) { it() }
        for (packet in listOf(prefix, nested, trailing, duplicate, hugeDeclaredString,
                ByteBuffer.allocate(4097), call("attach", mapOf("version" to 1.0)))) {
            assertFalse(SecretCredentialCodecBounds.methodCall(packet))
            assertArrayEquals(SecretCredentialStatus.INVALID_REQUEST.envelope(), messenger.receive(packet))
        }
        assertTrue(endpoint.requests.isEmpty())
    }

    @Test fun replyPrecedesQueuedWorkAndDetachStillRunsOwnedCleanup() {
        val messenger = Messenger()
        val endpoint = Endpoint()
        val queue = mutableListOf<() -> Unit>()
        var owned: ByteArray? = null
        var ran = false
        endpoint.receive = { request ->
            owned = (request as SecretCredentialRequest.Submit).primary.copyOf()
            SecretCredentialDispatch(SecretCredentialStatus.ACCEPTED) {
                ran = true
                owned!!.fill(0)
            }
        }
        val channel = SecretCredentialChannel(messenger, endpoint, queue::add)
        assertArrayEquals(SecretCredentialStatus.ACCEPTED.envelope(), messenger.receive(call("submitCredential",
            identity.fields() + mapOf("primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null))))
        assertFalse(ran)
        assertTrue(owned!!.any { it != 0.toByte() })
        channel.close()
        assertEquals(1, endpoint.detached)
        queue.single().invoke()
        assertTrue(ran)
        assertTrue(owned!!.all { it == 0.toByte() })
    }

    @Test fun outboundAckIsBoundedAndDuplicateReplyCannotRunCallbackTwice() {
        val messenger = Messenger()
        val endpoint = Endpoint()
        val channel = SecretCredentialChannel(messenger, endpoint) { it() }
        var completed = 0
        var reply: Any? = null
        channel.activate(identity) { completed++; reply = it }
        val outbound = checkNotNull(messenger.sent)
        val callback = checkNotNull(messenger.pending)
        val ack = identity.fields() + ("accepted" to true)
        callback.reply(codec.encodeSuccessEnvelope(ack).apply { flip() })
        callback.reply(codec.encodeSuccessEnvelope(ack).apply { flip() })
        assertEquals(1, completed)
        assertEquals(ack, reply)
        assertTrue((0 until outbound.position()).all { outbound.get(it) == 0.toByte() })
        channel.activate(identity) { completed++; reply = it }
        messenger.pending!!.reply(codec.encodeErrorEnvelope("forbidden", "arbitrary error", ByteArray(2000)).apply { flip() })
        assertEquals(2, completed)
        assertNull(reply)
    }

    @Test fun endpointExceptionReturnsOnlyCleanupStatusAndWipesDecodedInput() {
        val messenger = Messenger()
        val endpoint = Endpoint().apply { receive = { throw IllegalStateException("fixture") } }
        SecretCredentialChannel(messenger, endpoint) { it() }
        assertArrayEquals(SecretCredentialStatus.CLEANUP_UNCERTAIN.envelope(), messenger.receive(call("submitCredential",
            identity.fields() + mapOf("primary" to byteArrayOf(49, 50, 51, 52, 53, 54), "confirmation" to null))))
        assertEquals(1, endpoint.failed)
        assertTrue((endpoint.requests.single() as SecretCredentialRequest.Submit).primary.all { it == 0.toByte() })
    }
}
