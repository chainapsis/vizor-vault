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
    private val publishSessionState: () -> Boolean,
    private val sessionDeliveryFailed: () -> Unit,
    private val wordInterrupted: () -> Unit = {},
    private val secretInput: ((String, Any?, (Map<String, Any?>) -> Unit) -> Unit)? = null,
    private val wordDisplay: ((String, WordDisplayRequest, (WordDisplayReply) -> Unit) -> Unit)? = null,
) : AutoCloseable {
    private val codec = StandardMethodCodec.INSTANCE
    private var closed = false
    private var transportFaulted = false
    private var peerAttached = false
    private val pending = mutableSetOf<PendingReply>()

    init {
        messenger.setMessageHandler(CredentialOperationProtocol.channel) { message, reply ->
            val response = PendingReply(reply).also(pending::add)
            var decoded: Any? = null
            try {
                // Bounds, flat shape, duplicate keys and declared lengths precede codec allocation.
                val method = CredentialCodecBounds.methodName(message)
                val maxKeys = when (method) { "recoveryInput.submit" -> 7; "passphraseAccount.submit" -> 5; else -> 6 }
                val maxInputBytes = if (method == "passphraseAccount.submit") 256 else 64
                if (closed || transportFaulted || !CredentialCodecBounds.methodCall(message, maxKeys, maxInputBytes)) response.send(null)
                else {
                    val call = codec.decodeMethodCall(message!!.asReadOnlyBuffer())
                    decoded = call.arguments
                    if (call.method.startsWith("wordDisplay.") || call.method.startsWith("quizDisplay.")) {
                        val request = WordDisplayRequest.parse(call.method, decoded)
                        if (request == null) {
                            val identity = WordDisplayRequest.failureIdentity(call.method, decoded)
                            if (identity == null) response.send(null)
                            else response.sendWords(WordDisplayReply.Failed(identity, WordDisplayFailure.INVALID_REQUEST))
                        } else if (wordDisplay == null) response.send(null)
                        else wordDisplay.invoke(call.method, request, response::sendWords)
                    } else if (call.method.startsWith("recoveryInput.") || call.method == "recoveryCheck.verify" || call.method.startsWith("passphraseAccount.")) {
                        if (secretInput == null) response.send(null)
                        else secretInput.invoke(call.method, decoded, response::sendInput)
                    } else {
                        val command = CredentialOperationProtocol.parse(call.method, decoded)
                        if (command == null) response.send(null)
                        else {
                            if (command == CredentialOperationCommand.PrivacyAttach) peerAttached = true
                            endpoint.receive(command, response::send)
                        }
                    }
                }
            } catch (_: Exception) {
                failTransport()
                response.send(null)
            } finally {
                CredentialOperationProtocol.erase(decoded)
            }
        }
    }

    private inner class PendingReply(private val binary: BinaryMessenger.BinaryReply) {
        private val sent = AtomicBoolean(false)
        /** The purpose owner adopts input synchronously; this reply owns its byte arrays. */
        fun sendInput(fields: Map<String, Any?>) {
            var encoded: ByteBuffer? = null
            var attempted = false
            try {
                if (!sent.compareAndSet(false, true)) return
                pending.remove(this)
                encoded = codec.encodeSuccessEnvelope(if (closed || !readySession { CredentialOperationProtocol.erase(fields) }) null else fields)
                check(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
                attempted = true
                binary.reply(encoded)
            } catch (_: Exception) {
                failTransport()
                if (!attempted) {
                    encoded?.let(::eraseEncoded)
                    encoded = codec.encodeSuccessEnvelope(null)
                    runCatching { binary.reply(encoded) }
                }
            } finally {
                CredentialOperationProtocol.erase(fields)
                encoded?.let(::eraseEncoded)
            }
        }
        fun sendWords(reply: WordDisplayReply) {
            var packet: ByteBuffer? = null
            var attempted = false
            try {
                if (!sent.compareAndSet(false, true)) return
                pending.remove(this)
                val ready = !closed && readySession { if (reply is WordDisplayReply.Words) reply.erase() }
                packet = WordDisplayPacket.encode(if (!ready)
                    WordDisplayReply.Failed(reply.request, if (closed) WordDisplayFailure.INACTIVE else WordDisplayFailure.UNAVAILABLE) else reply)
                // Flutter 3.50.0: DartMessenger.Reply -> FlutterJNI -> JNI MallocMapping::Copy
                // copies [0,position) synchronously before return; detach still reaches finally.
                attempted = true
                binary.reply(packet)
                if (ready && reply is WordDisplayReply.Words) runCatching { reply.published() }
            } catch (_: Exception) {
                // Cancellation may synchronously settle the parent. Release this reply first.
                packet?.let(WordDisplayPacket::wipe)
                if (reply is WordDisplayReply.Words) reply.erase()
                failTransport()
                if (!attempted) {
                    packet?.let(WordDisplayPacket::wipe)
                    packet = WordDisplayPacket.encode(WordDisplayReply.Failed(reply.request, WordDisplayFailure.UNAVAILABLE))
                    runCatching { binary.reply(packet) }
                }
            }
            finally {
                packet?.let(WordDisplayPacket::wipe)
                if (reply is WordDisplayReply.Words) reply.erase()
            }
        }
        fun send(reply: CredentialOperationReply?) {
            if (!sent.compareAndSet(false, true)) return
            pending.remove(this)
            var fields: Map<String, Any?>? = null
            var encoded: ByteBuffer? = null
            try {
                try {
                    fields = if (closed || !readySession()) null else reply?.fields()
                    encoded = codec.encodeSuccessEnvelope(fields)
                    check(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
                } catch (_: Exception) {
                    encoded?.let(::eraseEncoded)
                    encoded = codec.encodeSuccessEnvelope(null)
                    failTransport()
                }
                binary.reply(encoded)
            } catch (_: Exception) {
                failTransport()
            } finally {
                // Need.fields owns this capability copy. Purpose payloads retain their own owners.
                if (reply is CredentialOperationReply.Step && reply.step is CredentialOperationStep.Need)
                    (fields?.get("token") as? ByteArray)?.fill(0)
                // Android Flutter JNI copies the direct response before BinaryReply.reply returns.
                encoded?.let(::eraseEncoded)
            }
        }
    }

    fun privacyCover(tuple: AppPrivacyTuple, held: Boolean) =
        event(if (!held && tuple.state == AppPrivacyState.LOCKED) "privacyLockSettled" else "privacyCover", tuple.fields())
    fun sessionState(fields: Map<String, Any>): Boolean = event("sessionState", fields)

    fun biometricStarted(operation: String, name: String) =
        event("biometricStarted", mapOf("version" to 1, "operation" to operation, "biometricName" to name))

    fun operationRevoked(operation: String, reason: String) {
        require(CredentialOperationProtocol.operation(operation) && reason in CredentialOperationProtocol.revocationReasons)
        event("operationRevoked", mapOf("version" to 1, "operation" to operation, "reason" to reason))
    }

    private fun event(method: String, fields: Map<String, Any>): Boolean {
        if (closed || transportFaulted) return false
        var encoded: ByteBuffer? = null
        try {
            if (method != "sessionState" && !readySession()) return false
            encoded = codec.encodeMethodCall(MethodCall(method, fields))
            check(encoded.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
            // No event response, visual ACK or subscriber can hold a native operation result.
            if (method == "sessionState" && peerAttached) messenger.send(CredentialOperationProtocol.channel, encoded) { reply ->
                if (!closed && reply == null) { sessionDeliveryFailed(); failTransport() }
            } else messenger.send(CredentialOperationProtocol.channel, encoded)
            return !transportFaulted
        } catch (_: Exception) { failTransport(); return false }
        finally {
            // PlatformViewAndroid::DispatchPlatformMessage synchronously copies this buffer.
            encoded?.let(::eraseEncoded)
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        messenger.setMessageHandler(CredentialOperationProtocol.channel, null)
        runCatching(wordInterrupted)
        runCatching(endpoint::engineDetached)
        pending.toList().forEach { it.send(null) }
        // Transport settlement never frees a native coordinator's accepted worker borrow.
    }

    private fun failTransport() {
        if (transportFaulted) return
        transportFaulted = true
        runCatching(wordInterrupted)
        runCatching(endpoint::transportFailed)
    }

    private fun readySession(beforeFailure: () -> Unit = {}): Boolean {
        if (!transportFaulted && runCatching(publishSessionState).getOrDefault(false) && !transportFaulted) return true
        beforeFailure()
        failTransport()
        return false
    }

    private fun eraseEncoded(buffer: ByteBuffer) {
        for (index in 0 until buffer.position()) buffer.put(index, 0)
    }
}
