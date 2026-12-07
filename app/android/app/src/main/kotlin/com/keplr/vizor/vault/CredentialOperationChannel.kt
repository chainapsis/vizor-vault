package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean

internal interface CredentialOperationEndpoint {
    /** Copy/adopt input before returning; complete on the messenger's owning thread. */
    fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit)
    fun engineDetached()
    fun transportFailed()
}

/** One bounded security transport. Its replies never wait for rendering. */
internal class CredentialOperationChannel(
    private val messenger: BinaryMessenger,
    private val endpoint: CredentialOperationEndpoint,
) : AutoCloseable {
    private val codec = StandardMethodCodec.INSTANCE
    private var closed = false
    private val pending = mutableSetOf<PendingReply>()

    init {
        messenger.setMessageHandler(CredentialOperationProtocol.channel) { message, reply ->
            val response = PendingReply(reply).also(pending::add)
            var decoded: Any? = null
            try {
                // Bounds, flat shape, duplicate keys and declared lengths precede codec allocation.
                if (closed || !CredentialCodecBounds.methodCall(message)) response.send(null)
                else {
                    val call = codec.decodeMethodCall(message!!.asReadOnlyBuffer())
                    decoded = call.arguments
                    val command = CredentialOperationProtocol.parse(call.method, decoded)
                    if (command == null) response.send(null)
                    else endpoint.receive(command, response::send)
                }
            } catch (_: Exception) {
                runCatching(endpoint::transportFailed)
                response.send(null)
            } finally {
                CredentialOperationProtocol.erase(decoded)
            }
        }
    }

    private inner class PendingReply(private val binary: BinaryMessenger.BinaryReply) {
        private val sent = AtomicBoolean(false)
        fun send(reply: CredentialOperationReply?) {
            if (!sent.compareAndSet(false, true)) return
            pending.remove(this)
            var fields: Map<String, Any?>? = null
            var encoded: ByteBuffer? = null
            try {
                try {
                    fields = if (closed) null else reply?.fields()
                    encoded = codec.encodeSuccessEnvelope(fields)
                    check(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
                } catch (_: Exception) {
                    encoded?.let(::eraseEncoded)
                    encoded = codec.encodeSuccessEnvelope(null)
                    runCatching(endpoint::transportFailed)
                }
                binary.reply(encoded)
            } catch (_: Exception) {
                runCatching(endpoint::transportFailed)
            } finally {
                // Need.fields owns this capability copy. Purpose payloads retain their own owners.
                if (reply is CredentialOperationReply.Step && reply.step is CredentialOperationStep.Need)
                    (fields?.get("token") as? ByteArray)?.fill(0)
                // Android Flutter JNI copies the direct response before BinaryReply.reply returns.
                encoded?.let(::eraseEncoded)
            }
        }
    }

    fun privacyCover(tuple: AppPrivacyTuple) = event("privacyCover", tuple.fields())

    fun operationRevoked(operation: String, reason: String) {
        require(CredentialOperationProtocol.operation(operation) && reason in CredentialOperationProtocol.revocationReasons)
        event("operationRevoked", mapOf("version" to 1, "operation" to operation, "reason" to reason))
    }

    private fun event(method: String, fields: Map<String, Any>) {
        if (closed) return
        var encoded: ByteBuffer? = null
        try {
            encoded = codec.encodeMethodCall(MethodCall(method, fields))
            check(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
            // No event response, visual ACK or subscriber can hold a native operation result.
            messenger.send(CredentialOperationProtocol.channel, encoded)
        } catch (_: Exception) { runCatching(endpoint::transportFailed) }
        finally {
            // PlatformViewAndroid::DispatchPlatformMessage synchronously copies this buffer.
            encoded?.let(::eraseEncoded)
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        messenger.setMessageHandler(CredentialOperationProtocol.channel, null)
        runCatching(endpoint::engineDetached)
        pending.toList().forEach { it.send(null) }
        // Transport settlement never frees a native coordinator's accepted worker borrow.
    }

    private fun eraseEncoded(buffer: ByteBuffer) {
        for (index in 0 until buffer.position()) buffer.put(index, 0)
    }
}
