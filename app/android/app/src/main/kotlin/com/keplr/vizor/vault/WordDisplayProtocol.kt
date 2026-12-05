package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class WordDisplayRequest(val id: String, val generation: Long? = null, val revision: Long? = null) {
    init {
        require(CredentialOperationProtocol.operation(id))
        require(if (generation == null) revision == null else generation > 0 && revision != null && revision > 0)
    }
    val setup get() = generation != null
    fun fields(): Map<String, Any> = buildMap {
        put("version", 1); put("id", id)
        if (setup) { put("generation", checkNotNull(generation)); put("revision", checkNotNull(revision)) }
    }
    companion object {
        fun parse(method: String, value: Any?): WordDisplayRequest? {
            if (method !in methods) return null
            val fields = value as? Map<*, *> ?: return null
            val setup = method.startsWith("wordDisplay.setup.")
            if (fields.keys != (if (setup) setOf("version", "id", "generation", "revision") else setOf("version", "id")) ||
                fields["version"] !is Int || fields["version"] != 1 || !CredentialOperationProtocol.operation(fields["id"])) return null
            return WordDisplayRequest(fields["id"] as String,
                if (setup) positive(fields["generation"]) ?: return null else null,
                if (setup) positive(fields["revision"]) ?: return null else null)
        }
        private fun positive(value: Any?): Long? = when (value) {
            is Int -> value.toLong().takeIf { it > 0 }
            is Long -> value.takeIf { it > 0 }
            else -> null
        }
        val methods = setOf("wordDisplay.phrase.awaitTerminal", "wordDisplay.phrase.consume",
            "wordDisplay.setup.awaitTerminal", "wordDisplay.setup.consume")
    }
}

internal enum class WordDisplayFailure(val wire: String) {
    INVALID_REQUEST("invalidRequest"), DENIED("denied"), STALE_READ("staleRead"), BUSY("busy"),
    INACTIVE("inactive"), CAPTURE("capture"), EXPOSURE("exposure"), EXPIRED("expired"),
    UNAVAILABLE("unavailable"), CLEANUP_UNCERTAIN("cleanupUncertain")
}
internal enum class WordDisplayEnd(val wire: String) {
    CLOSED("closed"), CANCELLED("cancelled"), CONTINUED("continued"), INTERRUPTED("interrupted"),
    CAPTURE("capture"), EXPOSURE("exposure"), EXPIRED("expired")
}

internal sealed interface WordDisplayReply {
    val request: WordDisplayRequest
    class Failed(override val request: WordDisplayRequest, val code: WordDisplayFailure) : WordDisplayReply
    class Ended(override val request: WordDisplayRequest, val reason: WordDisplayEnd, val uncertain: Boolean) : WordDisplayReply {
        init { require(request.setup || reason != WordDisplayEnd.CONTINUED) }
    }
    /** Only zeroizable native indices and the public dictionary are borrowed during synchronous encoding. */
    class Words(override val request: WordDisplayRequest, val dictionary: List<String>,
        val index: (Int) -> Int?, val erase: () -> Unit) : WordDisplayReply
}

/** StandardMethodCodec success envelope, without a word list or a generic secret encoder. */
internal object WordDisplayPacket {
    fun encode(reply: WordDisplayReply): ByteBuffer {
        val packet = ByteBuffer.allocateDirect(CredentialOperationProtocol.maxEnvelopeBytes).order(ByteOrder.nativeOrder())
        return encode(reply, packet)
    }
    private fun encode(reply: WordDisplayReply, packet: ByteBuffer): ByteBuffer {
        try {
            packet.put(0) // success envelope
            packet.put(13); packet.put((if (reply.request.setup) 6 else 4).toByte())
            string(packet, "version"); packet.put(3); packet.putInt(1)
            string(packet, "id"); string(packet, reply.request.id)
            if (reply.request.setup) {
                string(packet, "generation"); integer(packet, checkNotNull(reply.request.generation))
                string(packet, "revision"); integer(packet, checkNotNull(reply.request.revision))
            }
            string(packet, "status")
            when (reply) {
                is WordDisplayReply.Words -> {
                    // Validate all indices before any word bytes enter the mutable packet.
                    repeat(24) { position -> check(reply.index(position)?.let { it in reply.dictionary.indices } == true) }
                    string(packet, "words"); string(packet, "words"); packet.put(12); packet.put(24)
                    repeat(24) { position ->
                        val word = reply.dictionary[checkNotNull(reply.index(position))]
                        check(word.length in 1..8 && word.all { it in 'a'..'z' })
                        string(packet, word)
                    }
                }
                is WordDisplayReply.Failed -> {
                    string(packet, "failed"); string(packet, "code"); string(packet, reply.code.wire)
                }
                is WordDisplayReply.Ended -> {
                    // Ended has one more entry than the other variants.
                    packet.put(2, (if (reply.request.setup) 7 else 5).toByte())
                    string(packet, "ended"); string(packet, "reason"); string(packet, reply.reason.wire)
                    string(packet, "cleanup"); string(packet, if (reply.uncertain) "uncertain" else "settled")
                }
            }
            check(packet.position() <= CredentialOperationProtocol.maxEnvelopeBytes)
            return packet
        } catch (failure: Exception) { wipe(packet); throw failure }
    }

    private fun string(packet: ByteBuffer, value: String) {
        check(value.length < 254 && value.all { it.code in 0..127 })
        packet.put(7); packet.put(value.length.toByte())
        value.forEach { packet.put(it.code.toByte()) }
    }
    private fun integer(packet: ByteBuffer, value: Long) {
        packet.put(4)
        packet.putLong(value)
    }
    fun wipe(packet: ByteBuffer) { for (i in 0 until packet.capacity()) packet.put(i, 0) }
}
