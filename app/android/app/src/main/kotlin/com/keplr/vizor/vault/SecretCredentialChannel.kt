package com.keplr.vizor.vault

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicBoolean

/** Validate allocation sizes and the flat wire shape before the generic codec. */
internal object SecretCredentialCodecBounds {
    fun methodCall(message: ByteBuffer?): Boolean = scan(message) { buffer ->
        string(buffer) != null && flatMap(buffer)
    }

    fun frameReply(message: ByteBuffer?): Boolean = scan(message) { buffer ->
        buffer.get().toInt() == 0 && flatMap(buffer)
    }

    private fun scan(message: ByteBuffer?, inspect: (ByteBuffer) -> Boolean): Boolean {
        if (message == null || message.remaining() !in 1..SecretCredentialProtocol.maxEnvelopeBytes) return false
        val buffer = message.asReadOnlyBuffer().order(ByteOrder.nativeOrder())
        return try { inspect(buffer) && !buffer.hasRemaining() } catch (_: RuntimeException) { false }
    }

    private fun size(buffer: ByteBuffer, max: Int): Int? {
        val marker = buffer.get().toInt() and 255
        val count = when (marker) {
            254 -> buffer.char.code
            255 -> buffer.int
            else -> marker
        }
        return count.takeIf { it in 0..max }
    }

    private fun string(buffer: ByteBuffer): String? {
        if (buffer.get().toInt() != 7) return null
        val length = size(buffer, 64) ?: return null
        if (length > buffer.remaining()) return null
        val bytes = ByteArray(length)
        buffer.get(bytes)
        return String(bytes, StandardCharsets.UTF_8)
    }

    private fun flatMap(buffer: ByteBuffer): Boolean {
        if (buffer.get().toInt() != 13) return false
        val count = size(buffer, 6) ?: return false
        val keys = HashSet<String>()
        repeat(count) {
            val key = string(buffer) ?: return false
            if (!keys.add(key) || !scalar(buffer)) return false
        }
        return true
    }

    private fun scalar(buffer: ByteBuffer): Boolean = when (buffer.get().toInt()) {
        0, 1, 2 -> true
        3 -> { buffer.int; true }
        4 -> { buffer.long; true }
        7, 8 -> {
            val length = size(buffer, 64)
            if (length == null || length > buffer.remaining()) false
            else { buffer.position(buffer.position() + length); true }
        }
        // No nested maps/lists, big integers or typed numeric arrays occur in
        // these closed requests/ACKs. Reject them before codec allocation.
        else -> false
    }
}

internal data class SecretCredentialDispatch(
    val status: SecretCredentialStatus,
    /** Native has copied/adopted all input before this is queued after reply. */
    val afterReply: (() -> Unit)? = null,
)

internal interface SecretCredentialEndpoint {
    fun receive(request: SecretCredentialRequest): SecretCredentialDispatch
    fun engineDetached()
    fun transportFailed()
}

/** Dedicated bounded transport. It neither compares credentials nor releases owners. */
internal class SecretCredentialChannel(
    private val messenger: BinaryMessenger,
    private val endpoint: SecretCredentialEndpoint,
    private val post: (() -> Unit) -> Unit,
) : AutoCloseable {
    private val codec = StandardMethodCodec.INSTANCE
    private var closed = false

    init {
        messenger.setMessageHandler(SecretCredentialProtocol.channel) { message, reply ->
            var decoded: Any? = null
            val dispatch = try {
                if (closed) SecretCredentialDispatch(SecretCredentialStatus.UNAVAILABLE)
                else if (!SecretCredentialCodecBounds.methodCall(message))
                    SecretCredentialDispatch(SecretCredentialStatus.INVALID_REQUEST)
                else {
                    val call = codec.decodeMethodCall(message!!.asReadOnlyBuffer())
                    decoded = call.arguments
                    val request = SecretCredentialProtocol.parse(call.method, decoded)
                    if (request == null) SecretCredentialDispatch(SecretCredentialStatus.INVALID_REQUEST)
                    else try { endpoint.receive(request) } catch (_: RuntimeException) {
                        runCatching(endpoint::transportFailed)
                        SecretCredentialDispatch(SecretCredentialStatus.CLEANUP_UNCERTAIN)
                    }
                }
            } catch (_: RuntimeException) {
                SecretCredentialDispatch(SecretCredentialStatus.INVALID_REQUEST)
            } finally {
                SecretCredentialProtocol.eraseDecodedInputs(decoded)
            }
            val bytes = dispatch.status.envelope()
            reply.reply(ByteBuffer.allocateDirect(bytes.size).put(bytes))
            // In particular, attach never waits for an end-of-frame callback,
            // and submit adoption never waits for the comparison worker.
            // An adopted buffer may already belong to the queued native work.
            // It must run its exact-owner rejection/erase path even on detach.
            dispatch.afterReply?.let { next ->
                try { post(next) } catch (_: RuntimeException) { runCatching(endpoint::transportFailed) }
            }
        }
    }

    fun present(identity: SecretCredentialIdentity, frame: SecretCredentialFrame, completed: (Any?) -> Unit) =
        call("presentCredential", frame.fields(identity), completed)

    fun activate(identity: SecretCredentialIdentity, completed: (Any?) -> Unit) =
        call("activateCredential", identity.fields(), completed)

    fun conceal(identity: SecretCredentialIdentity, reason: CredentialConcealReason, completed: (Any?) -> Unit) =
        call("concealCredential", identity.fields() + ("reason" to reason.wire), completed)

    fun release(identity: SecretCredentialIdentity, completed: (Any?) -> Unit) =
        call("releaseCredential", identity.fields(), completed)

    private fun call(method: String, arguments: Map<String, Any?>, completed: (Any?) -> Unit) {
        if (closed) { completed(null); return }
        val encoded = try { codec.encodeMethodCall(MethodCall(method, arguments)) }
        catch (_: RuntimeException) { completed(null); return }
        val length = encoded.position()
        if (length !in 1..SecretCredentialProtocol.maxEnvelopeBytes) {
            eraseOwned(encoded, length)
            completed(null)
            return
        }
        val settled = AtomicBoolean(false)
        try {
            messenger.send(SecretCredentialProtocol.channel, encoded) { message ->
                if (!settled.compareAndSet(false, true)) return@send
                var decoded: Any? = null
                try {
                    if (!closed && SecretCredentialCodecBounds.frameReply(message)) {
                        // Bounds rejected error envelopes before the codec can
                        // construct any free-text FlutterException/details.
                        decoded = codec.decodeEnvelope(message!!.asReadOnlyBuffer())
                    }
                } catch (_: RuntimeException) { decoded = null }
                try { completed(decoded) } finally {
                    SecretCredentialProtocol.eraseDecodedInputs(decoded)
                    eraseOwned(encoded, length)
                }
            }
        } catch (_: RuntimeException) {
            if (settled.compareAndSet(false, true)) {
                eraseOwned(encoded, length)
                completed(null)
            }
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        messenger.setMessageHandler(SecretCredentialProtocol.channel, null)
        endpoint.engineDetached()
        // Outstanding engine borrows are not wiped before their reply/end.
        // Outgoing messages contain only bounded presentation metadata.
    }

    private fun eraseOwned(buffer: ByteBuffer, length: Int) {
        for (index in 0 until length) buffer.put(index, 0.toByte())
    }
}
