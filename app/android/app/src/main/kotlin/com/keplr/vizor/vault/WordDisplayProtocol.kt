package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class WordDisplayRequest(val id: String, val generation: Long? = null, val revision: Long? = null,
    val round: Int? = null, val slot: Int? = null) {
    init {
        require(CredentialOperationProtocol.operation(id))
        require(if (generation == null) revision == null else generation > 0 && revision != null && revision > 0)
        require(round == null || generation != null && round in 1..24)
        require(slot == null || round != null && slot in 1..5)
    }
    val setup get() = generation != null
    fun fields(): Map<String, Any> = buildMap {
        put("version", 1); put("id", id)
        if (setup) { put("generation", checkNotNull(generation)); put("revision", checkNotNull(revision)) }
        round?.let { put("round", it) }
    }
    companion object {
        fun parse(method: String, value: Any?): WordDisplayRequest? {
            if (method !in methods) return null
            val fields = value as? Map<*, *> ?: return null
            val setup = !method.startsWith("wordDisplay.phrase.")
            val quiz = method == "quizDisplay.setup.choose" || method == "wordDisplay.setup.advance" && "round" in fields
            val keys = if (setup) setOf("version", "id", "generation", "revision") else setOf("version", "id")
            if (fields.keys != keys + (if (quiz) setOf("round") else emptySet()) +
                (if (method == "quizDisplay.setup.choose") setOf("slot") else emptySet()) ||
                fields["version"] !is Int || fields["version"] != 1 || !CredentialOperationProtocol.operation(fields["id"])) return null
            return WordDisplayRequest(fields["id"] as String,
                if (setup) positive(fields["generation"]) ?: return null else null,
                if (setup) positive(fields["revision"]) ?: return null else null,
                if (quiz) positive(fields["round"])?.takeIf { it <= 24 }?.toInt() ?: return null else null,
                if (method == "quizDisplay.setup.choose") positive(fields["slot"])?.takeIf { it <= 5 }?.toInt() ?: return null else null)
        }
        fun failureIdentity(method: String, value: Any?): WordDisplayRequest? {
            if (method !in methods) return null
            val fields = value as? Map<*, *> ?: return null
            val identity = fields.filterKeys { it in setOf("version", "id", "generation", "revision", "round") }
            return parse(if (method.startsWith("wordDisplay.phrase.")) "wordDisplay.phrase.consume"
                else "wordDisplay.setup.advance", identity)
        }
        private fun positive(value: Any?): Long? = when (value) {
            is Int -> value.toLong().takeIf { it > 0 }
            is Long -> value.takeIf { it > 0 }
            else -> null
        }
        val methods = setOf("wordDisplay.phrase.awaitTerminal", "wordDisplay.phrase.consume",
            "wordDisplay.setup.awaitTerminal", "wordDisplay.setup.consume", "wordDisplay.setup.advance", "quizDisplay.setup.choose")
    }
}

internal enum class WordDisplayFailure(val wire: String) {
    INVALID_REQUEST("invalidRequest"), DENIED("denied"), STALE_READ("staleRead"), BUSY("busy"),
    INACTIVE("inactive"), CAPTURE("capture"), EXPOSURE("exposure"), EXPIRED("expired"),
    UNAVAILABLE("unavailable"), CLEANUP_UNCERTAIN("cleanupUncertain")
}
internal enum class WordDisplayEnd(val wire: String) {
    CLOSED("closed"), CANCELLED("cancelled"), CONTINUED("continued"), INTERRUPTED("interrupted"),
    CAPTURE("capture"), EXPOSURE("exposure"), EXPIRED("expired"), SUSPENDED("suspended")
}

internal sealed interface WordDisplayReply {
    val request: WordDisplayRequest
    class Failed(override val request: WordDisplayRequest, val code: WordDisplayFailure) : WordDisplayReply
    class Ended(override val request: WordDisplayRequest, val reason: WordDisplayEnd, val uncertain: Boolean) : WordDisplayReply {
        init { require(request.setup || reason !in setOf(WordDisplayEnd.CONTINUED, WordDisplayEnd.SUSPENDED)) }
    }
    /** Only zeroizable native indices and the public dictionary are borrowed during synchronous encoding. */
    class Words(override val request: WordDisplayRequest, val dictionary: List<String>,
        val index: (Int) -> Int?, val erase: () -> Unit, val triesLeft: Int? = null,
        val published: () -> Unit = {}) : WordDisplayReply
    class Retired(override val request: WordDisplayRequest, val uncertain: Boolean) : WordDisplayReply
    class Answered(override val request: WordDisplayRequest, val correct: Boolean, val triesLeft: Int) : WordDisplayReply
    class Advanced(override val request: WordDisplayRequest, val phase: SetupBackupPhase) : WordDisplayReply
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
            val identityFields = if (!reply.request.setup) 2 else if (reply.request.round == null) 4 else 5
            val extraFields = when (reply) {
                is WordDisplayReply.Words -> if (reply.request.round == null) 2 else 4
                is WordDisplayReply.Ended, is WordDisplayReply.Answered, is WordDisplayReply.Advanced -> 3
                else -> 2
            }
            packet.put(13); packet.put((identityFields + extraFields).toByte())
            string(packet, "version"); packet.put(3); packet.putInt(1)
            string(packet, "id"); string(packet, reply.request.id)
            if (reply.request.setup) {
                string(packet, "generation"); integer(packet, checkNotNull(reply.request.generation))
                string(packet, "revision"); integer(packet, checkNotNull(reply.request.revision))
            }
            reply.request.round?.let { string(packet, "round"); packet.put(3); packet.putInt(it) }
            string(packet, "status")
            when (reply) {
                is WordDisplayReply.Words -> {
                    val quiz = reply.request.round != null
                    val count = if (quiz) 5 else 24
                    require(!quiz || reply.triesLeft?.let { it in 1..3 } == true)
                    // Validate all indices before any word bytes enter the mutable packet.
                    repeat(count) { position ->
                        val index = reply.index(position)
                        check(index != null && index in reply.dictionary.indices)
                        if (quiz) repeat(position) { previous -> check(reply.index(previous) != index) }
                    }
                    string(packet, if (quiz) "choices" else "words")
                    if (quiz) {
                        string(packet, "phase"); string(packet, "quizReady")
                        string(packet, "triesLeft"); packet.put(3); packet.putInt(checkNotNull(reply.triesLeft))
                    }
                    string(packet, if (quiz) "choices" else "words"); packet.put(12); packet.put(count.toByte())
                    repeat(count) { position ->
                        val word = reply.dictionary[checkNotNull(reply.index(position))]
                        check(word.length in 1..8 && word.all { it in 'a'..'z' })
                        string(packet, word)
                    }
                }
                is WordDisplayReply.Failed -> {
                    string(packet, "failed"); string(packet, "code"); string(packet, reply.code.wire)
                }
                is WordDisplayReply.Ended -> {
                    string(packet, "ended"); string(packet, "reason"); string(packet, reply.reason.wire)
                    string(packet, "cleanup"); string(packet, if (reply.uncertain) "uncertain" else "settled")
                }
                is WordDisplayReply.Retired -> {
                    string(packet, "retired"); string(packet, "cleanup"); string(packet, if (reply.uncertain) "uncertain" else "settled")
                }
                is WordDisplayReply.Answered -> {
                    require(reply.request.round != null && reply.triesLeft in (if (reply.correct) 1..3 else 0..2))
                    string(packet, "answered"); string(packet, "feedback"); string(packet, if (reply.correct) "correct" else "wrong")
                    string(packet, "triesLeft"); packet.put(3); packet.putInt(reply.triesLeft)
                }
                is WordDisplayReply.Advanced -> {
                    require(reply.request.round == null && reply.phase in setOf(SetupBackupPhase.CONFIRMED, SetupBackupPhase.EXHAUSTED))
                    string(packet, "advanced"); string(packet, "phase"); string(packet, reply.phase.wire)
                    string(packet, "cleanup"); string(packet, "settled")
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
