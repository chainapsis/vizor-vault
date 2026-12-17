package com.keplr.vizor.vault

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom

/**
 * Interprets native round packets on the adapter itself. Preparation records the
 * candidate on the original stage so the lifecycle can abort it even if a later
 * check fails. Only the lifecycle owns the active operation and cleanup fault.
 */
internal sealed class SigningRoundPackets(
    protected val scheduler: VaultScheduler,
    protected val native: SigningRoundNative,
    private val jsonDecoder: ((ByteArray) -> Map<String, Any?>)?,
) {
    protected abstract fun latchCleanupFault()

    protected enum class Phase { SCANNING, STOPPING, STOPPED, PREPARING, REVIEW, AUTH, IDLE, CLOSING }
    protected class Stage(
        val alias: String,
        val scan: ByteArray,
        val replacementCandidate: Boolean,
    ) {
        var phase = Phase.SCANNING
        var ownerCurrent: () -> Boolean = { true }
        var capture: ScanCaptureRecord? = null
        var captureBinding: SelectedScanBinding? = null
        var unique = 0
        var expected = 0
        var hidden: ByteArray? = null
        var workerRunning = false
        var nativeClosed = false
        var intakeCleanupStarted = false
        var lateCleanup = false
        @Volatile var candidate: ByteArray? = null
        var commitStarted = false
        var deferredPayload: PreparedReview? = null
        var resumePreparation: (() -> Unit)? = null
        var deferredCompletion: ((Result<Map<String, Any?>>) -> Unit)? = null
        val cancelWaiters = mutableListOf<() -> Unit>()
        val terminalWaiters = mutableListOf<(Result<Boolean>) -> Unit>()
        fun erase() {
            deferredPayload?.erase(); deferredPayload = null
            resumePreparation = null; deferredCompletion = null
            scan.fill(0); hidden?.fill(0); candidate?.fill(0)
        }
    }
    protected class Review(
        val id: String, val handle: ByteArray, val retire: ByteArray,
        val binding: ByteArray, val requestDigest: String,
        val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        fun erase() { handle.fill(0); retire.fill(0); binding.fill(0) }
    }
    protected class CommittedHandoff(
        val originalId: String, val alias: String, val candidate: ByteArray,
        val scan: ByteArray,
    ) {
        fun erase() { candidate.fill(0); scan.fill(0) }
    }
    protected class PreparedReview(
        val outcome: Int,
        val candidate: ByteArray,
        val terminal: ByteArray,
        val pair: ByteArray,
        val nativeId: String?,
        val ownerId: String,
        val review: Review?,
        val reply: Map<String, Any?>?,
        val handoff: CommittedHandoff?,
    ) {
        fun erase() {
            candidate.fill(0); terminal.fill(0); pair.fill(0)
            review?.erase(); handoff?.erase()
        }
    }

    protected fun prepareReview(id: String, previousNativeId: String?, stage: Stage): PreparedReview {
        val candidate = ByteArray(32)
        val retire = ByteArray(32)
        val terminal = ByteArray(32)
        val binding = ByteArray(32)
        val pair = ByteArray(64)
        var transferred = false
        try {
            val packet = native.prepareHidden(checkNotNull(stage.hidden)) ?: fail(VaultFailureCode.NATIVE)
            val outcome: Int
            val bytes: Int
            try {
                requireCanonicalPacket(packet, 204, ::roundHiddenFailure)
                val input = ByteBuffer.wrap(packet)
                input.int
                outcome = input.int
                input.get(candidate); input.get(retire); input.get(terminal)
                input.get(binding); bytes = input.int; input.get(pair)
                if (outcome == 2) {
                    if (candidate.any { it != 0.toByte() } || retire.any { it != 0.toByte() } ||
                        terminal.any { it != 0.toByte() } || binding.any { it != 0.toByte() } || bytes != 0) {
                        fail(VaultFailureCode.NATIVE)
                    }
                    requirePair(pair)
                    transferred = true
                    return PreparedReview(outcome, candidate, terminal, pair, null, id, null, null, null)
                }
                if (outcome !in setOf(1, 3)) fail(VaultFailureCode.NATIVE)
                requireToken(candidate)
                // Keep the exact capability even if later descriptor validation fails.
                stage.candidate = candidate
                if (outcome == 1 && stage.replacementCandidate ||
                    outcome == 3 && !stage.replacementCandidate) fail(VaultFailureCode.NATIVE)
                requireToken(retire); requireToken(terminal); requireToken(binding)
                if (bytes !in 1..ResponseLimits.maximumReviewBytes || pair.any { it != 0.toByte() }) {
                    fail(VaultFailureCode.NATIVE)
                }
            } finally { packet.fill(0) }
            val snapshot = native.preparedReview(candidate) ?: fail(VaultFailureCode.NATIVE)
            val root = try {
                if (snapshot.size !in 68..(68 + ResponseLimits.maximumReviewBytes)) fail(VaultFailureCode.NATIVE)
                val snapshotStatus = ByteBuffer.wrap(snapshot).int
                if (snapshotStatus != 0) {
                    if (snapshot.size != 68 || (4 until snapshot.size).any { snapshot[it] != 0.toByte() }) {
                        fail(VaultFailureCode.NATIVE)
                    }
                    throw statusFailure(snapshotStatus, roundReviewFailure(snapshotStatus))
                }
                if (snapshot.size != 68 + bytes) fail(VaultFailureCode.NATIVE)
                if (!(0 until 32).all { snapshot[it + 4] == candidate[it] } ||
                    !(0 until 32).all { snapshot[it + 36] == binding[it] }) fail(VaultFailureCode.NATIVE)
                decodeObject(snapshot.copyOfRange(68, snapshot.size)).also {
                    if (!validSigningRoundReview(it, binding.hex()) { VaultNetwork.fromWire(native.selectedNetwork()).label }) fail(VaultFailureCode.NATIVE)
                }
            } finally { snapshot.fill(0) }
            val nativeId = root["operation_id"] as? String ?: fail(VaultFailureCode.NATIVE)
            if (nativeId.length != 64 || nativeId.any { it !in "0123456789abcdef" }) fail(VaultFailureCode.NATIVE)
            val replacement = outcome == 3
            if (replacement != (previousNativeId != null && previousNativeId != nativeId)) fail(VaultFailureCode.NATIVE)
            val nextId = if (replacement) randomId() else id
            val review = Review(
                randomId(), ByteArray(32), retire, binding,
                root["request_digest"] as String,
                (root["member_count"] as Number).toInt(),
                ((root["projected_response_geometry"] as Map<*, *>)["canonical_bytes"] as Number).toInt(),
                ((root["projected_response_geometry"] as Map<*, *>)["fragment_count"] as Number).toInt(),
            )
            val reply = mapOf("version" to 1, "outcome" to if (replacement) "replaced" else "reviewed",
                "id" to id, "ownerId" to nextId, "phase" to "reviewing",
                "reviewId" to review.id, "binding" to binding.hex(), "review" to root)
            val handoff = CommittedHandoff(id, stage.alias, candidate.copyOf(), stage.scan.copyOf())
            transferred = true
            return PreparedReview(outcome, candidate, terminal, pair, nativeId, nextId, review, reply, handoff)
        } finally {
            if (!transferred) {
                if (stage.candidate !== candidate) candidate.fill(0)
                retire.fill(0); terminal.fill(0); binding.fill(0); pair.fill(0)
            } else if (retire.all { it == 0.toByte() }) {
                // Replay owns no review or binding.
                retire.fill(0); binding.fill(0)
            }
        }
    }

    protected fun commitReview(prepared: PreparedReview) {
        val direct = runCatching { native.commitPrepared(prepared.candidate, checkNotNull(prepared.review).binding) }
        var deliveryFailure = direct.exceptionOrNull()
        var authoritativeFailure = direct.isFailure
        if (direct.isSuccess) {
            val packet = direct.getOrNull()
            if (packet != null) {
                try {
                    val decoded = runCatching { readCommitted(packet, prepared) }
                    if (decoded.isSuccess) return
                    deliveryFailure = decoded.exceptionOrNull()
                    authoritativeFailure = packet.size == 104 && ByteBuffer.wrap(packet).int != 0 &&
                        (4 until packet.size).all { packet[it] == 0.toByte() }
                } finally { packet.fill(0) }
            }
        }
        // Query once after an ambiguous delivery; never resubmit the commit.
        val query = native.preparedState(prepared.candidate) ?: fail(VaultFailureCode.NATIVE)
        try {
            readCommitted(query, prepared)
            // An admission failure after native commit is cleanup, not adoption.
            if (authoritativeFailure) throw checkNotNull(deliveryFailure)
        } catch (error: Throwable) {
            throw deliveryFailure ?: error
        } finally { query.fill(0) }
    }

    private fun readCommitted(packet: ByteArray, prepared: PreparedReview) {
        requireCanonicalPacket(packet, 104, ::roundCommitFailure)
        if (ByteBuffer.wrap(packet, 4, 4).int != 2) fail(VaultFailureCode.NATIVE)
        requireTokenAt(packet, 8)
        val review = checkNotNull(prepared.review)
        if (!(0 until 32).all { packet[it + 40] == review.retire[it] } ||
            !(0 until 32).all { packet[it + 72] == prepared.terminal[it] }) fail(VaultFailureCode.NATIVE)
        packet.copyInto(review.handle, 0, 8, 40)
    }

    private fun requireCanonicalPacket(packet: ByteArray, size: Int, failure: (Int) -> VaultFailureCode) {
        if (packet.size != size) fail(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0 && (4 until packet.size).any { packet[it] != 0.toByte() }) fail(VaultFailureCode.NATIVE)
        if (status != 0) throw statusFailure(status, failure(status))
    }

    protected fun approveReview(review: Review, terminal: ByteArray): Pair<ByteArray, Long>? {
        val packet = native.approve(review.handle, review.binding, terminal)
        try {
            requirePacket(packet, 40)
            val value = ByteBuffer.wrap(packet); value.position(36)
            // Validate the bounded action deadline before creating a lease owner.
            requireTokenAt(packet, 4)
            val deadline = protectedActionDeadline(scheduler.now(), value.int.toLong())
                ?: fail(VaultFailureCode.NATIVE)
            val lease = packet.copyOfRange(4, 36)
            if (scheduler.now() >= deadline) {
                try { rollbackApproval(lease) } finally { lease.fill(0) }
                return null
            }
            return lease to deadline
        } finally { packet.fill(0) }
    }

    protected fun rollbackApproval(lease: ByteArray) {
        val packet = native.rollback(lease)
        try {
            requirePacket(packet, 4)
        } finally {
            packet.fill(0)
        }
    }

    protected fun requirePacket(packet: ByteArray, size: Int) { if (packet.size != size) fail(VaultFailureCode.NATIVE); requireStatus(packet) }
    protected fun requireStatus(packet: ByteArray) { if (packet.size < 4) fail(VaultFailureCode.NATIVE); val status = ByteBuffer.wrap(packet).int; if (status != 0) throw statusFailure(status) }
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
    protected fun statusFailure(status: Int, failure: VaultFailureCode = roundPacketFailure(status)): VaultFailure {
        if (failure == VaultFailureCode.STORAGE) latchCleanupFault()
        return if (failure in vaultRequestRefusalFailures) nativeStatusFailure(status) else VaultFailure(failure)
    }
    protected fun decodeObject(bytes: ByteArray): Map<String, Any?> = try {
        jsonDecoder?.invoke(bytes) ?: run {
        val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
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
