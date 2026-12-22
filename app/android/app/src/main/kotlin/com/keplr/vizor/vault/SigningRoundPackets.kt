package com.keplr.vizor.vault

import org.json.JSONArray
import org.json.JSONObject
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom

/** Canonical 4-byte native status + 48-byte direct round scan payload. */
internal const val DIRECT_ROUND_SCAN_PACKET_BYTES = 52

internal fun directRoundScanPacketStatus(packet: ByteArray): Int =
    if (packet.size == DIRECT_ROUND_SCAN_PACKET_BYTES) packet.packetReader().int else -1

/**
 * Interprets native round packets. A packet that contradicts Rust's contract
 * latches the cleanup fault; only the owner holds the active operation.
 */
internal sealed class SigningRoundPackets(
    protected val scheduler: VaultScheduler,
    protected val native: SigningRoundNative,
    private val jsonDecoder: ((ByteArray) -> Map<String, Any?>)?,
) {
    protected abstract fun latchCleanupFault()

    protected class Review(
        val id: String, val handle: ByteArray, val binding: ByteArray, val requestDigest: String,
        val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        fun erase() { handle.fill(0); binding.fill(0) }
    }
    /** A review Rust prepared, or with no [review] a replay of the response [pair]. */
    protected class PreparedReview(
        val candidate: ByteArray, val pair: ByteArray, val nativeId: String? = null, val ownerId: String? = null,
        val review: Review? = null, val reply: Map<String, Any?> = emptyMap(),
    ) {
        fun erase() { candidate.fill(0); pair.fill(0); review?.erase() }
    }

    /** The scan token, and whether a retained response makes this scan a replacement. */
    protected fun beginScan(): Pair<ByteArray, Boolean> {
        val packet = native.begin()
        try {
            fun malformed(): Nothing { latchCleanupFault(); fail(VaultFailureCode.STORAGE) }
            if (packet.size != DIRECT_ROUND_SCAN_PACKET_BYTES) malformed()
            val value = packet.packetReader()
            val status = value.int
            if (status != 0) {
                if ((4 until packet.size).any { packet[it] != 0.toByte() }) malformed()
                throw statusFailure(status, roundBeginFailure(status))
            }
            val token = ByteArray(32).also(value::get)
            val unique = value.int; val expected = value.int; val state = value.int; val frameReply = value.int
            if (frameReply != 0) malformed()
            if (token.all { it == 0.toByte() } || unique != 0 || expected != 0 || state !in setOf(0, 4)) {
                token.fill(0); malformed()
            }
            return token to (state == 4)
        } finally { packet.fill(0) }
    }

    protected fun prepareReview(id: String, previousNativeId: String?, scan: ByteArray, replacementCandidate: Boolean): PreparedReview {
        val candidate = ByteArray(32)
        val binding = ByteArray(32)
        val pair = ByteArray(64)
        var transferred = false
        try {
            val packet = native.prepareHidden(scan) ?: fail(VaultFailureCode.NATIVE)
            val outcome: Int
            val bytes: Int
            try {
                requireCanonicalPacket(packet, 204, ::roundHiddenFailure)
                val input = packet.packetReader()
                input.int
                outcome = input.int
                input.get(candidate); input.position(input.position() + 64)
                input.get(binding); bytes = input.int; input.get(pair)
            } finally { packet.fill(0) }
            if (outcome == 2) {
                requirePair(pair)
                return PreparedReview(candidate, pair).also { transferred = true }
            }
            if (outcome != if (replacementCandidate) 3 else 1) fail(VaultFailureCode.NATIVE)
            requireToken(candidate); requireToken(binding)
            val snapshot = native.preparedReview(candidate) ?: fail(VaultFailureCode.NATIVE)
            val root = try {
                if (snapshot.size < 68) fail(VaultFailureCode.NATIVE)
                val status = snapshot.packetReader().int
                // The round rolls back next, as on iOS; a read refusal is not a cleanup fault.
                if (status != 0) {
                    if (snapshot.size != 68 || (4 until 68).any { snapshot[it] != 0.toByte() }) fail(VaultFailureCode.NATIVE)
                    throw statusFailure(status, roundReviewFailure(status), latch = false)
                }
                if (snapshot.size != 68 + bytes || !(0 until 32).all { snapshot[it + 4] == candidate[it] } ||
                    !(0 until 32).all { snapshot[it + 36] == binding[it] }) fail(VaultFailureCode.NATIVE)
                decodeObject(snapshot.copyOfRange(68, snapshot.size))
            } finally { snapshot.fill(0) }
            val facts = signingRoundReviewFacts(root) ?: fail(VaultFailureCode.NATIVE)
            val replacement = outcome == 3
            if (replacement != (previousNativeId != null && previousNativeId != facts.operationId)) fail(VaultFailureCode.NATIVE)
            val nextId = if (replacement) randomId() else id
            val review = Review(randomId(), ByteArray(32), binding, facts.requestDigest,
                facts.memberCount, facts.canonicalBytes, facts.fragmentCount)
            val reply = mapOf("version" to 1, "outcome" to if (replacement) "replaced" else "reviewed",
                "id" to id, "ownerId" to nextId, "phase" to "reviewing",
                "reviewId" to review.id, "binding" to binding.hex(), "review" to root)
            return PreparedReview(candidate, pair, facts.operationId, nextId, review, reply).also { transferred = true }
        } finally {
            if (!transferred) { candidate.fill(0); binding.fill(0); pair.fill(0) }
        }
    }

    protected fun commitReview(prepared: PreparedReview) {
        val review = checkNotNull(prepared.review)
        // Rust repeats the same receipt, so a reply lost in delivery is asked for once more.
        val packet = native.commitPrepared(prepared.candidate, review.binding)
            ?: native.commitPrepared(prepared.candidate, review.binding) ?: fail(VaultFailureCode.NATIVE)
        try {
            requireCanonicalPacket(packet, 104, ::roundCommitFailure)
            if (packet.packetReader(4, 4).int != 2) fail(VaultFailureCode.NATIVE)
            requireTokenAt(packet, 8)
            packet.copyInto(review.handle, 0, 8, 40)
        } finally { packet.fill(0) }
    }

    private fun requireCanonicalPacket(packet: ByteArray, size: Int, failure: (Int) -> VaultFailureCode) {
        if (packet.size != size) fail(VaultFailureCode.NATIVE)
        val status = packet.packetReader().int
        if (status != 0 && (4 until packet.size).any { packet[it] != 0.toByte() }) fail(VaultFailureCode.NATIVE)
        if (status != 0) throw statusFailure(status, failure(status))
    }

    protected fun approveReview(review: Review): ByteArray {
        val packet = native.approve(review.handle, review.binding)
        try {
            requirePacket(packet, 36)
            requireTokenAt(packet, 4)
            return packet.copyOfRange(4, 36)
        } finally { packet.fill(0) }
    }

    protected fun requirePacket(packet: ByteArray, size: Int) { if (packet.size != size) fail(VaultFailureCode.NATIVE); requireStatus(packet) }
    protected fun requireStatus(packet: ByteArray) { if (packet.size < 4) fail(VaultFailureCode.NATIVE); val status = packet.packetReader().int; if (status != 0) throw statusFailure(status) }
    private fun requireTokenAt(bytes: ByteArray, offset: Int) {
        if ((offset until offset + 32).all { bytes[it] == 0.toByte() }) fail(VaultFailureCode.NATIVE)
    }
    protected fun requireToken(token: ByteArray) {
        if (token.size != 32) fail(VaultFailureCode.NATIVE)
        requireTokenAt(token, 0)
    }
    protected fun requirePair(pair: ByteArray) {
        if (pair.size != 64) fail(VaultFailureCode.NATIVE)
        requireTokenAt(pair, 0)
        requireTokenAt(pair, 32)
    }
    protected fun fail(code: VaultFailureCode): Nothing = throw VaultFailure(code)
    protected fun <T> failure(code: VaultFailureCode): Result<T> = Result.failure(VaultFailure(code))
    protected fun statusFailure(
        status: Int, failure: VaultFailureCode = roundPacketFailure(status), latch: Boolean = true,
    ): VaultFailure {
        if (latch && failure == VaultFailureCode.STORAGE) latchCleanupFault()
        return if (failure in vaultRequestRefusalFailures) nativeStatusFailure(status) else VaultFailure(failure)
    }
    protected fun decodeObject(bytes: ByteArray): Map<String, Any?> = try {
        jsonDecoder?.invoke(bytes) ?: run {
        val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(bytes.packetReader()).toString()
        @Suppress("UNCHECKED_CAST")
        val result = jsonValue(JSONObject(text), 0) as? Map<String, Any?>
        result ?: fail(VaultFailureCode.NATIVE)
        }
    } finally { bytes.fill(0) }
    private fun jsonValue(value: Any?, depth: Int): Any? {
        if (depth > 24) fail(VaultFailureCode.NATIVE)
        return when (value) {
            JSONObject.NULL, null -> null
            is JSONObject -> value.keys().asSequence().associateWith { jsonValue(value.get(it), depth + 1) }
            is JSONArray -> List(value.length()) { jsonValue(value.get(it), depth + 1) }
            is String, is Int, is Long, is Boolean -> value
            else -> fail(VaultFailureCode.NATIVE)
        }
    }
    protected fun randomId(): String = ByteArray(32).also(SecureRandom()::nextBytes).hex()
    protected fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
}
