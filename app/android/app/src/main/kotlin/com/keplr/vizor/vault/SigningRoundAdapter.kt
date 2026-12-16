package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.lang.ref.WeakReference

/** This numeric group controls refusal rollback and the post-admission event. */
// BEGIN generated request refusals (scripts/generate-native-status.py)
internal val vaultRequestRefusalStatuses = setOf(1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33)
// END generated request refusals

/** Local failures still select their existing post-admission delivery path. */
private val localRequestRefusals = setOf(
    VaultFailureCode.INVALID_INPUT, VaultFailureCode.BINDING_MISMATCH,
    VaultFailureCode.SIGNING_FAILED, VaultFailureCode.NETWORK_MISMATCH,
    VaultFailureCode.RESOURCE_LIMIT, VaultFailureCode.UNSUPPORTED_ADDRESS,
    VaultFailureCode.CONSENSUS_BRANCH_EXPIRY, VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED,
    VaultFailureCode.UNSUPPORTED_REQUEST, VaultFailureCode.UNSUPPORTED_VERSION,
    VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE, VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT,
    VaultFailureCode.ORCHARD_INFLOW, VaultFailureCode.SAPLING_NEW_FUNDS,
    VaultFailureCode.MIXED_PURPOSE, VaultFailureCode.EXPIRY_OUT_OF_RANGE,
    VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED,
)

internal fun VaultFailure.signingRefusal(id: String): Map<String, Any?>? {
    val refusal = nativeStatus?.toInt()?.let { it in vaultRequestRefusalStatuses } ?: (code in localRequestRefusals)
    if (!refusal) return null
    val result = signingErrorResult().toMutableMap()
    diagnostic?.let { result["diagnostic"] = it.wire() }
    return mapOf("version" to 1, "kind" to "sharedSpend", "id" to id, "phase" to "error", "result" to result)
}

internal class AndroidSigningRoundAdapter(
    scheduler: VaultScheduler,
    native: SigningRoundNative,
    protected: SharedSpendProtectedAccess,
    foreground: () -> Boolean,
    registerCamera: (String) -> Boolean,
    clearCamera: (String) -> Unit,
    event: (Map<String, Any?>) -> Unit,
    jsonDecoder: ((ByteArray) -> Map<String, Any?>)? = null,
    beginKeepAwake: (String) -> Boolean = { true },
    endKeepAwake: (String) -> Unit = {},
    private val approvalPresentationClear: (String) -> Boolean = { true },
    preparationAdmission: () -> Unit = {},
) : SigningRoundLifecycle(
    scheduler, native, protected, foreground, registerCamera, clearCamera, event,
    jsonDecoder, beginKeepAwake, endKeepAwake, preparationAdmission,
) {
    @Synchronized fun finish(id: String, reviewId: String, binding: String, completion: (Result<Map<String, Any?>>) -> Unit) {
        finish(id, reviewId, binding, {}, completion)
    }

    @Synchronized fun finish(id: String, reviewId: String, binding: String, admitted: () -> Unit,
        completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        if (!approvalPresentationClear(id)) return completion(failure(VaultFailureCode.BUSY))
        val current = operation?.takeIf { it.id == id && it.phase == Phase.REVIEW }
        val review = current?.review?.takeIf { it.id == reviewId && it.binding.hex() == binding }
        if (current == null || review == null) return completion(failure(VaultFailureCode.CANCELLED))
        if (!live(current)) {
            terminate(id) { completion(failure(VaultFailureCode.CANCELLED)) }
            return
        }
        // Exact review authority in the next caller action confirms delivery.
        current.handoff?.erase(); current.handoff = null
        val approved = runCatching {
            val packet = native.approve(review.handle, review.binding, current.terminal!!)
            try {
                requirePacket(packet, 40)
                val value = ByteBuffer.wrap(packet); value.position(36)
                // Validate the bounded action deadline before creating a lease owner.
                requireTokenAt(packet, 4)
                val deadline = protectedActionDeadline(scheduler.now(), value.int.toLong())
                    ?: fail(VaultFailureCode.NATIVE)
                // A valid budget can elapse between validation and the lease copy.
                if (scheduler.now() >= deadline) return@runCatching null
                packet.copyOfRange(4, 36) to deadline
            } finally { packet.fill(0) }
        }
        if (approved.isFailure) { terminate(id) { completion(Result.failure(approved.exceptionOrNull()!!)) }; return }
        val (lease, actionDeadline) = approved.getOrThrow()
            ?: return completion(failure(VaultFailureCode.EXPIRED))
        current.lease = lease; current.phase = Phase.AUTH
        try { admitted() } catch (failure: Exception) {
            terminate(id) { completion(Result.failure(failure)) }
            return
        }
        protectedAccess.finishRound(id, lease, review.retire, current.terminal!!, actionDeadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.AUTH || current.review !== review) {
                    result.getOrNull()?.fill(0); completion(failure(VaultFailureCode.CANCELLED)); return@synchronized
                }
                val failure = (result.exceptionOrNull() as? VaultFailure)?.code
                if (failure == VaultFailureCode.CANCELLED && live(current)) {
                    val rolledBack = runCatching {
                        val packet = native.rollback(lease)
                        try {
                            requirePacket(packet, 4)
                        } finally {
                            packet.fill(0)
                        }
                    }
                    if (rolledBack.isSuccess) {
                        current.lease?.fill(0)
                        current.lease = null
                        current.phase = Phase.REVIEW

                        completion(Result.failure(checkNotNull(result.exceptionOrNull())))
                    } else {
                        terminate(id) { completion(Result.failure(rolledBack.exceptionOrNull()!!)) }
                    }
                    return@synchronized
                }
                val replied = result.mapCatching { bytes ->
                    val pair = ByteArray(64)
                    try {
                        if (bytes.size != 64) fail(VaultFailureCode.NATIVE)
                        bytes.copyInto(pair, endIndex = pair.size)
                        requirePair(pair)
                        current.response = Response(pair, review.requestDigest, review.binding.hex(),
                            review.itemCount, review.canonicalBytes, review.frameCount)
                        current.review?.erase(); current.review = null
                        current.lease?.fill(0); current.lease = null
                        current.phase = Phase.IDLE
                        responseReply(current)
                    } finally {
                        if (current.response?.pair !== pair) pair.fill(0)
                        bytes.fill(0)
                    }
                }
                if (replied.isFailure) {
                    // The event and credential completion can arrive in either order.
                    (replied.exceptionOrNull() as? VaultFailure)?.signingRefusal(current.id)?.let { refusal ->
                        scheduler.main { event(refusal) }
                    }
                    terminate(id) { completion(replied) }
                } else {
                    protectedAccess.cancel { cleanup ->
                        if (cleanup.isFailure) { latchCleanupFault(); terminate(id) { completion(failure(VaultFailureCode.STORAGE)) } }
                        else { completion(replied) }
                    }
                }
            }
        }
    }

    @Synchronized fun conceal(id: String, displayId: String, completion: (Boolean) -> Unit) {
        val current = operation?.takeIf { it.id == id }
        val response = current?.response
        if (current == null || response == null || response.displayId != displayId) { completion(false); return }
        response.displayId = null
        afterFrame(current) { completion(true) }
    }

    @Synchronized fun redisplay(id: String): Result<Map<String, Any?>> = runCatching {
        val current = operation?.takeIf { it.id == id && it.phase != Phase.CLOSING } ?: fail(VaultFailureCode.CANCELLED)
        if (current.stage != null || current.review != null || current.frameRunning) fail(VaultFailureCode.BUSY)
        responseReply(current)
    }

    @Synchronized fun frame(
        id: String, displayId: String, index: Int, originalUse: AndroidVaultStorageGate.Use,
        originalCurrent: () -> Boolean, completion: (Result<RoundResponseFrame>) -> Unit,
    ) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id }
        val response = current?.response
        val metadata = response?.metadata
        fun reject(code: VaultFailureCode) {
            try { completion(failure(code)) } finally { originalUse.close() }
        }
        if (current == null || response == null || metadata == null || response.displayId != displayId ||
            !originalCurrent() || !live(current) || metadata.countForSlot(index) == null) {
            reject(VaultFailureCode.CANCELLED); return
        }
        if (current.frameRunning) { reject(VaultFailureCode.BUSY); return }
        current.frameRunning = true
        val display = response.pair.copyOfRange(0, 32)
        val acknowledgement = response.pair.copyOfRange(32, 64)
        fun acknowledged() {
            current.frameRunning = false
            try {
                val waiters = current.frameDrain.toList(); current.frameDrain.clear()
                waiters.forEach { it() }
            } finally {
                // A destroyed Activity may already have abandoned its exact
                // root. Keep this child until pending native cleanup also ACKs.
                if (operation === current && current.terminating) current.cleanup.add { originalUse.close() }
                else originalUse.close()
            }
        }
        try { scheduler.worker {
            val result = try { runCatching { native.responseFrame(display, acknowledgement, index) } }
                finally { display.fill(0); acknowledgement.fill(0) }
            scheduler.main {
                synchronized(this) {
                    var produced: RoundResponseFrame? = null
                    val reply = result.mapCatching { packet ->
                        try {
                            if (operation !== current || current.response !== response || response.displayId != displayId ||
                                !originalCurrent() || !live(current)) fail(VaultFailureCode.CANCELLED)
                            produced = parseRoundResponseFrame(packet, index, metadata)

                            checkNotNull(produced)
                        } finally { packet.fill(0) }
                    }
                    try { completion(reply) } finally { produced?.close(); acknowledged() }
                }
            }
        } } catch (failure: Throwable) {
            display.fill(0); acknowledgement.fill(0)
            try { completion(Result.failure(failure)) } finally { acknowledged() }
        }
    }

    @Synchronized fun displayId(id: String): String? = operation?.takeIf { it.id == id }?.response?.displayId
}

/** The queued hint cannot strongly retain the callback's Activity or custody root. */
internal class SelectedScanHintDelivery(callback: (Map<String, Any?>) -> Unit,
    private val hint: Map<String, Any?>, private val debt: ScanCaptureRecord.Debt) : Runnable {
    private val recipient = WeakReference(callback)
    override fun run() {
        try { debt.promoteActor(recipient)?.invoke(hint + ("kind" to "selectedScanStateChanged")) }
        catch (_: Throwable) { debt.failCapture() }
        finally { debt.close() }
    }
}
