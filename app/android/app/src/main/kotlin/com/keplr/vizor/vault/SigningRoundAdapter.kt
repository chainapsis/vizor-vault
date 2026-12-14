package com.keplr.vizor.vault

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.lang.ref.WeakReference
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom

/** Private platform packets; none of these capabilities cross MethodChannel. */
internal interface SigningRoundNative {
    fun begin(): ByteArray
    fun frame(scan: ByteArray, fragment: ByteArray): ByteArray
    fun stopped(scan: ByteArray): ByteArray
    fun hidden(hidden: ByteArray): ByteArray
    fun review(review: ByteArray): ByteArray
    fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray): ByteArray
    fun rollback(lease: ByteArray): ByteArray
    fun redisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray
    fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray
    fun cancel(scan: ByteArray): Int
    fun conceal(request: ByteArray): Int
    fun terminate(terminal: ByteArray): Int
}

internal object DirectSigningRoundNative : SigningRoundNative {
    override fun begin() = NativeBridge.roundScanBegin()
    override fun frame(scan: ByteArray, fragment: ByteArray) = NativeBridge.roundScanFrame(scan, fragment)
    override fun stopped(scan: ByteArray) = NativeBridge.roundCameraStopped(scan)
    override fun hidden(hidden: ByteArray) = NativeBridge.roundAcknowledgeHidden(hidden)
    override fun review(review: ByteArray) = NativeBridge.vaultRoundReview(review)
    override fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray) = NativeBridge.roundApproveObserved(review, binding, terminal)
    override fun rollback(lease: ByteArray) = NativeBridge.roundRollback(lease)
    override fun redisplay(display: ByteArray, acknowledgement: ByteArray) = NativeBridge.roundRedisplay(display, acknowledgement)
    override fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int) = NativeBridge.roundResponseFrame(display, acknowledgement, index)
    override fun cancel(scan: ByteArray) = NativeBridge.roundCancelIntake(scan)
    override fun conceal(request: ByteArray) = NativeBridge.roundConcealRequest(request)
    override fun terminate(terminal: ByteArray) = NativeBridge.roundTerminalCancel(terminal)
}

/** Presentation adapter for the existing Rust owner, not a second verifier. */
/**
 * Rust's request refusals by status: exactly the statuses Rust names in
 * VaultNativeStatus::refusal_name, each to the failure whose lowercase name is
 * Rust's, with copy of its own in Flutter. A round's review and its finish in
 * MultiWalletStore both read this one table, so a refusal keeps its cause at either.
 */
internal val vaultRequestRefusals: Map<Int, VaultFailureCode> = mapOf(
    1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
    8 to VaultFailureCode.SIGNING_FAILED, 11 to VaultFailureCode.NETWORK_MISMATCH,
    13 to VaultFailureCode.RESOURCE_LIMIT, 19 to VaultFailureCode.UNSUPPORTED_ADDRESS,
    20 to VaultFailureCode.CONSENSUS_BRANCH_EXPIRY, 21 to VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED,
    22 to VaultFailureCode.UNSUPPORTED_REQUEST, 23 to VaultFailureCode.UNSUPPORTED_VERSION,
    26 to VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE, 27 to VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT,
    28 to VaultFailureCode.ORCHARD_INFLOW, 29 to VaultFailureCode.SAPLING_NEW_FUNDS,
    30 to VaultFailureCode.MIXED_PURPOSE, 31 to VaultFailureCode.EXPIRY_OUT_OF_RANGE,
    32 to VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED, 33 to VaultFailureCode.PQ_TRANSPARENT_NOT_OWNED,
)

internal class AndroidSigningRoundAdapter(
    private val scheduler: VaultScheduler,
    private val native: SigningRoundNative,
    private val protected: SharedSpendProtectedAccess,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val event: (Map<String, Any?>) -> Unit,
    private val jsonDecoder: ((ByteArray) -> Map<String, Any?>)? = null,
    private val beginKeepAwake: (String) -> Boolean = { true },
    private val endKeepAwake: (String) -> Unit = {},
    private val approvalPresentationClear: (String) -> Boolean = { true },
) {
    private enum class Phase { SCANNING, STOPPING, STOPPED, PREPARING, REVIEW, AUTH, IDLE, CLOSING }
    private class Stage(
        val alias: String,
        val scan: ByteArray,
        var lifetime: AndroidQrLifetime,
        val stagedFinalCandidate: Boolean,
    ) {
        var phase = Phase.SCANNING
        var capture: ScanCaptureRecord? = null
        var captureBinding: SelectedScanBinding? = null
        var unique = 0
        var expected = 0
        var hidden: ByteArray? = null
        var workerRunning = false
        var nativeClosed = false
        var lateCleanup = false
        val cancelWaiters = mutableListOf<() -> Unit>()
        val terminalWaiters = mutableListOf<(Result<Boolean>) -> Unit>()
        fun erase() { scan.fill(0); hidden?.fill(0) }
    }
    /** The hidden reply lends these arrays to validation until the operation adopts them. */
    private class PendingRoundHandles {
        val handle = ByteArray(32)
        val retire = ByteArray(32)
        val terminal = ByteArray(32)
        val pair = ByteArray(64)
        val binding = ByteArray(32)

        fun eraseUnclaimed(current: Operation) {
            // The terminal can transfer before review construction completes.
            if (current.terminal !== terminal) terminal.fill(0)
            if (current.review?.handle !== handle) {
                handle.fill(0)
                retire.fill(0)
                binding.fill(0)
            }
            // Replay only compares this pair with the retained response.
            pair.fill(0)
        }
    }
    private class Review(
        val id: String, val handle: ByteArray, val retire: ByteArray,
        val binding: ByteArray, val prior: Boolean, var lifetime: AndroidQrLifetime, val roundIndex: Long,
        val prefix: String, val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        fun erase() { handle.fill(0); retire.fill(0); binding.fill(0) }
    }
    private class Response(
        val pair: ByteArray, var lifetime: AndroidQrLifetime, val roundIndex: Long,
        val prefix: String, val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        var displayId: String? = null
        var metadata: RoundResponseMetadata? = null
        fun erase() { pair.fill(0); displayId = null; metadata = null }
    }
    private class Operation(var id: String) {
        var capture: ScanCaptureRecord? = null
        var captureAlias: String? = null
        var nativeOperationId: String? = null
        var unifiedAlias: String? = null
        var stage: Stage? = null
        var review: Review? = null
        var response: Response? = null
        var terminal: ByteArray? = null
        var prior = false
        var phase = Phase.IDLE
        var terminating = false
        var frameRunning = false
        val frameDrain = mutableListOf<() -> Unit>()
        var lease: ByteArray? = null
        val cleanup = mutableListOf<(Result<Boolean>) -> Unit>()
    }
    private var operation: Operation? = null
    private var fault = false
    val hasOwner get() = synchronized(this) { operation != null }
    val hasCleanupFault get() = synchronized(this) { fault }
    fun owns(id: String) = synchronized(this) { operation?.id == id }
    @Synchronized fun ownsStage(id: String, alias: String) = operation?.let {
        it.id == id && it.phase != Phase.CLOSING && it.stage?.let { stage -> stage.alias == alias && stage.phase != Phase.CLOSING } == true
    } == true

    @Synchronized fun presentationReady(id: String, alias: String): Boolean = operation?.let {
        it.id == id && it.unifiedAlias == alias && it.phase == Phase.REVIEW && it.stage == null &&
            it.review?.let { review -> live(it, review.lifetime) } == true
    } == true

    @Synchronized fun start(id: String): Result<SharedSpendAdoption> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        val current = operation ?: Operation(id).also { operation = it }
        if (current.id != id || current.stage != null || current.review != null || current.frameRunning || current.phase == Phase.CLOSING) {
            fail(VaultFailureCode.BUSY)
        }
        val packet = native.begin()
        val (scan, lifetime, stagedFinalCandidate) = try {
            requirePacket(packet, 56)
            val value = ByteBuffer.wrap(packet)
            value.int
            val token = ByteArray(32).also(value::get).also(::requireToken)
            if (value.int != 0 || value.int != 0) fail(VaultFailureCode.NATIVE)
            val captured = lifetime(value.int, value.int)
            val beginState = value.int
            if (beginState !in setOf(0, 4)) fail(VaultFailureCode.NATIVE)
            Triple(token, captured, beginState == 4)
        } catch (error: Exception) {
            if (current.terminal == null && current.response == null) operation = null
            throw error
        } finally { packet.fill(0) }
        if (stagedFinalCandidate && current.response == null) {
            val released = runCatching { native.cancel(scan) in setOf(0, 2, 5) }.getOrDefault(false)
            scan.fill(0)
            if (!released) fault = true
            if (current.terminal == null && current.response == null) operation = null
            fail(if (released) VaultFailureCode.NATIVE else VaultFailureCode.STORAGE)
        }
        current.unifiedAlias = null
        val alias = randomId()
        val stage = Stage(alias, scan, lifetime, stagedFinalCandidate)
        current.stage = stage
        current.response?.let { it.displayId = null }
        if (!registerCamera(alias)) {
            cancelStage(current, stage) {}
            fail(VaultFailureCode.BUSY)
        }
        if (!beginKeepAwake(id)) {
            cancelStage(current, stage) {}
            fail(VaultFailureCode.BUSY)
        }
        current.phase = Phase.SCANNING

        SharedSpendAdoption(alias, lifetime, stagedFinalCandidate)
    }

    @Synchronized fun ownsCamera(alias: String): Boolean = operation?.stage?.alias == alias
    @Synchronized fun cameraLifetime(alias: String) = operation?.stage?.takeIf { it.alias == alias }?.lifetime

    @Synchronized fun attachCapture(id: String, alias: String, capture: ScanCaptureRecord): Boolean {
        val current = operation?.takeIf { it.id == id } ?: return false
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.SCANNING } ?: return false
        if (stage.capture != null || capture.source.admission.handle != alias) return false
        stage.capture = capture
        current.capture = capture; current.captureAlias = alias
        return true
    }

    @Synchronized fun rejectUnified(scan: ByteArray) {
        if (runCatching { native.cancel(scan) }.getOrNull() !in setOf(0, 2, 5)) fault = true
    }

    @Synchronized fun adoptInitial(id: String, first: UnifiedRoundAdoption,
        capture: ScanCaptureRecord, activate: Boolean): Result<SharedSpendAdoption> = runCatching {
        scheduler.requireMain()
        if (operation != null || fault) {
            rejectUnified(first.scan)
            fail(VaultFailureCode.STORAGE)
        }
        val current = Operation(id)
        val alias = randomId()
        current.unifiedAlias = alias
        // Install cleanup identity and mailbox before exposing or scheduling selected work.
        val key = try { capture.selectRequest(
            capture.source,
            alias,
            first.unique,
            first.expected,
            first.lifetime,
            SelectedScanTransportBounds.ROUND,
        ) }
        catch (failure: Exception) { rejectUnified(first.scan); throw failure }
        val stage = Stage(alias, first.scan.copyOf(), first.lifetime, false).also {
            it.capture = capture; it.captureBinding = key; it.unique = first.unique; it.expected = first.expected
        }
        current.stage = stage
        current.capture = capture; current.captureAlias = alias
        operation = current
        try {
            if (!activate || !foreground()) fail(VaultFailureCode.CANCELLED)
            if (first.ready) {
                stage.phase = Phase.STOPPING
            }
            // Partial stays on the same paused physical capture; no new reservation or view.
            if (!first.ready && !beginKeepAwake(id)) fail(VaultFailureCode.BUSY)

            SharedSpendAdoption(alias, stage.lifetime, false)
        } catch (failure: Exception) {
            if ((failure as? VaultFailure)?.code == VaultFailureCode.STORAGE) fault = true
            cancelStage(current, stage) {}
            throw failure
        }
    }
    @Synchronized fun allowsCamera(alias: String): Boolean = operation?.let {
        it.stage?.let { stage -> stage.alias == alias && stage.phase == Phase.SCANNING && live(it, stage.lifetime) }
    } == true
    /** The final frame may land as transient inactivity begins; stopping its camera needs no foreground. */
    @Synchronized fun allowsStopped(alias: String): Boolean = operation?.let {
        it.stage?.let { stage -> stage.alias == alias && stage.phase == Phase.STOPPING && retained(it, stage.lifetime) }
    } == true

    /** Reacquire keep-awake after transient inactivity for a still-live scanning stage only. */
    @Synchronized fun restoreKeepAwake() {
        val current = operation ?: return
        val stage = current.stage ?: return
        if (!fault && stage.phase == Phase.SCANNING && live(current, stage.lifetime)) beginKeepAwake(current.id)
    }

    @Synchronized fun scanFrame(alias: String, fragment: ByteArray): Result<SharedSpendScanProgress> = runCatching {
        val current = operation ?: fail(VaultFailureCode.CANCELLED)
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.SCANNING }
            ?: fail(VaultFailureCode.CANCELLED)
        // Transient inactivity closes frame intake without retiring the stage.
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        if (!live(current, stage.lifetime)) fail(VaultFailureCode.EXPIRED)
        val packet = native.frame(stage.scan, fragment)
        try {
            if (packet.size != 56) fail(VaultFailureCode.NATIVE)
            val value = ByteBuffer.wrap(packet)
            val status = value.int
            if (status !in setOf(0, 4)) fail(statusCode(status))
            val scan = ByteArray(32).also(value::get)
            val matches = scan.contentEquals(stage.scan); scan.fill(0)
            val unique = value.int; val expected = value.int
            val observed = lifetime(value.int, value.int); val state = value.int
            if (!matches || unique !in 0..512 || expected !in 0..180 ||
                state !in 1..3 ||
                (state == 3) != (status == 0)) fail(VaultFailureCode.NATIVE)
            // Rust already consumed this frame. Inactivity that began meanwhile
            // must not discard its result; only identity and deadline apply.
            if (operation !== current || current.stage !== stage || !retained(current, stage.lifetime)) fail(VaultFailureCode.CANCELLED)
            stage.lifetime = if (stage.stagedFinalCandidate && state == 3) {
                observed
            } else {
                tighten(stage.lifetime, observed)
            }
            stage.unique = unique; stage.expected = expected
            if (state == 3) stage.phase = Phase.STOPPING
            else publishStageEvent(current, stage, "scanProgress", mapOf(
                "uniqueFragments" to unique, "expectedFragments" to expected,
                "lifetime" to channel(stage.lifetime),
            ))
            SharedSpendScanProgress(state == 3, unique, expected, stage.lifetime)
        } finally { packet.fill(0) }
    }.onFailure { error ->
        val current = operation
        val stage = current?.stage?.takeIf { it.alias == alias }
        if ((error as? VaultFailure)?.code != VaultFailureCode.INACTIVE &&
            current != null && stage != null && !current.terminating &&
            current.phase != Phase.CLOSING && stage.phase != Phase.CLOSING) publishStageEvent(current, stage, "error", mapOf(
            "code" to ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT),
        ))
    }

    @Synchronized fun cameraStopped(alias: String): Boolean = runCatching {
        scheduler.requireMain()
        val current = operation ?: return false
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.STOPPING } ?: return false
        recordStopped(current, stage, publish = true)
        true
    }.getOrDefault(false)

    private fun recordStopped(current: Operation, stage: Stage, publish: Boolean) {
        stage.capture?.let { if (!it.closedAndDrained) fail(VaultFailureCode.STORAGE) }
        val packet = native.stopped(stage.scan)
        try {
            requirePacket(packet, 44)
            stage.hidden = packet.copyOfRange(4, 36).also(::requireToken)
            val value = ByteBuffer.wrap(packet); value.position(36)
            stage.lifetime = tighten(stage.lifetime, lifetime(value.int, value.int))
            stage.phase = Phase.STOPPED
            clearCamera(stage.alias)
            if (publish) publishStageEvent(current, stage, "scanReady", mapOf(
                "handle" to stage.alias, "lifetime" to channel(stage.lifetime),
            ))
        } finally { packet.fill(0) }
    }

    @Synchronized fun acknowledgeHidden(id: String, alias: String, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return completion(failure(VaultFailureCode.CANCELLED))
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.STOPPED } ?: return completion(failure(VaultFailureCode.CANCELLED))
        if (stage.capture?.closedAndDrained == false) return completion(failure(VaultFailureCode.STORAGE))
        if (!live(current, stage.lifetime)) return completion(failure(VaultFailureCode.EXPIRED))
        // The scanner is rendered hidden; review and signing own no scan grant.
        endKeepAwake(id)
        stage.phase = Phase.PREPARING
        stage.workerRunning = true
        scheduler.worker {
            val prepared = runCatching { native.hidden(stage.hidden!!) }
            scheduler.main {
                synchronized(this) {
                    stage.workerRunning = false
                    if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING || stage.phase == Phase.CLOSING) {
                        retireLateHidden(current, stage, prepared.getOrNull(), current.terminating) {
                            finishStageCancellation(current, stage)
                            completion(failure(VaultFailureCode.CANCELLED))
                        }
                        return@synchronized
                    }
                    val result = prepared.mapCatching { packet ->
                        val pending = PendingRoundHandles()
                        try {
                            requirePacket(packet, 176)
                            val value = ByteBuffer.wrap(packet); value.int
                            val outcome = value.int
                            val handle = pending.handle.also(value::get)
                            val retire = pending.retire.also(value::get)
                            val terminal = pending.terminal.also(value::get)
                            val pair = pending.pair.also(value::get)
                            val observedLifetime = lifetime(value.int, value.int)
                            val preparedLifetime = when (outcome) {
                                1 -> {
                                    if (stage.stagedFinalCandidate) fail(VaultFailureCode.NATIVE)
                                    tighten(stage.lifetime, observedLifetime)
                                }
                                2 -> {
                                    if (!stage.stagedFinalCandidate) fail(VaultFailureCode.NATIVE)
                                    val held = current.response ?: fail(VaultFailureCode.NATIVE)
                                    if (held.lifetime.failure(scheduler.now()) != null) {
                                        fail(VaultFailureCode.EXPIRED)
                                    }
                                    val selected = tighten(stage.lifetime, observedLifetime)
                                    tighten(held.lifetime, selected).also { held.lifetime = it }
                                }
                                3 -> tighten(stage.lifetime, observedLifetime)
                                else -> fail(VaultFailureCode.NATIVE)
                            }
                            if (outcome == 3 && !stage.stagedFinalCandidate) {
                                fail(VaultFailureCode.NATIVE)
                            }
                            stage.lifetime = preparedLifetime
                            if (outcome == 1 || outcome == 3) {
                                requireToken(handle); requireToken(retire); requireToken(terminal)
                                if (pair.any { it != 0.toByte() }) fail(VaultFailureCode.NATIVE)
                                val reviewPacket = native.review(handle)
                                val facts = try {
                                    if (reviewPacket.size !in 77..(ResponseLimits.maximumReviewBytes + 76)) fail(VaultFailureCode.NATIVE)
                                    requireStatus(reviewPacket)
                                    val r = ByteBuffer.wrap(reviewPacket); r.int
                                    val returned = ByteArray(32).also(r::get)
                                    val exact = returned.contentEquals(handle); returned.fill(0)
                                    if (!exact) fail(VaultFailureCode.NATIVE)
                                    val binding = pending.binding.also(r::get)
                                    val reviewLifetime = lifetime(r.int, r.int)
                                    val root = decodeObject(reviewPacket.copyOfRange(76, reviewPacket.size))
                                    if (!validSigningRoundReview(root, binding.hex())) fail(VaultFailureCode.NATIVE)
                                    Triple(binding, reviewLifetime, root)
                                } finally { reviewPacket.fill(0) }
                                val nativeId = facts.third["operation_id"] as? String ?: fail(VaultFailureCode.NATIVE)
                                if (nativeId.length != 64 || nativeId.any { it !in "0123456789abcdef" }) fail(VaultFailureCode.NATIVE)
                                val priorNativeId = current.nativeOperationId
                                val replacement = outcome == 3
                                if (replacement != (priorNativeId != null && priorNativeId != nativeId)) {
                                    fail(VaultFailureCode.NATIVE)
                                }
                                current.nativeOperationId = nativeId
                                if (replacement) current.id = randomId()
                                current.response?.erase(); current.response = null
                                current.terminal?.fill(0); current.terminal = terminal
                                val roundIndex = roundIndex(facts.third["round_index"])
                                current.prior = roundIndex > 0
                                val review = Review(
                                    randomId(), handle, retire, facts.first, current.prior,
                                    tighten(preparedLifetime, facts.second), roundIndex,
                                    facts.third["projected_prefix_digest"] as String,
                                    ((facts.third["end_ordinal"] as Number).toLong() - (facts.third["first_ordinal"] as Number).toLong()).toInt(),
                                    ((facts.third["projected_response_geometry"] as Map<*, *>)["canonical_bytes"] as Number).toInt(),
                                    ((facts.third["projected_response_geometry"] as Map<*, *>)["fragment_count"] as Number).toInt(),
                                )
                                current.review = review
                                current.phase = Phase.REVIEW
                                mapOf("version" to 1, "outcome" to if (replacement) "replaced" else "reviewed", "id" to id, "ownerId" to current.id, "phase" to "reviewing",
                                    "reviewId" to review.id, "binding" to review.binding.hex(), "review" to facts.third,
                                    "lifetime" to channel(review.lifetime))
                            } else if (outcome == 2) {
                                if (handle.any { it != 0.toByte() } || retire.any { it != 0.toByte() } || terminal.any { it != 0.toByte() }) fail(VaultFailureCode.NATIVE)
                                requirePair(pair)
                                val held = current.response ?: fail(VaultFailureCode.NATIVE)
                                if (!held.pair.contentEquals(pair)) fail(VaultFailureCode.NATIVE)
                                current.phase = Phase.IDLE
                                responseReply(current) + mapOf("outcome" to "replay", "ownerId" to current.id)
                            } else fail(VaultFailureCode.NATIVE)
                        } finally {
                            pending.eraseUnclaimed(current)
                            packet.fill(0)
                        }
                    }
                    if (result.isSuccess) {
                        val queued = stage.terminalWaiters.toList()
                        stage.erase(); current.stage = null; completion(result)
                        queued.forEach { waiter ->
                            if (current.id != id) waiter(Result.success(false)) else terminate(id, waiter)
                        }
                    } else cancelStage(current, stage) {
                        completion(result)
                        stage.terminalWaiters.toList().forEach { terminate(id, it) }
                    }
                }
            }
        }
    }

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
        if (!live(current, review.lifetime)) {
            terminate(id) { completion(failure(VaultFailureCode.CANCELLED)) }
            return
        }
        val approved = runCatching {
            val packet = native.approve(review.handle, review.binding, current.terminal!!)
            try {
                requirePacket(packet, 44)
                val value = ByteBuffer.wrap(packet); value.position(36)
                // Leave the lease in the packet until both lifetime checks succeed.
                requireTokenAt(packet, 4)
                val deadline = lifetime(value.int, value.int).protectedActionDeadline(scheduler.now())
                    ?: return@runCatching null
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
        protected.finishRound(id, lease, review.retire, current.terminal!!, actionDeadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.AUTH || current.review !== review) {
                    result.getOrNull()?.fill(0); completion(failure(VaultFailureCode.CANCELLED)); return@synchronized
                }
                val failure = (result.exceptionOrNull() as? VaultFailure)?.code
                if (failure == VaultFailureCode.CANCELLED && live(current, review.lifetime)) {
                    val rolledBack = runCatching {
                        val packet = native.rollback(lease)
                        try {
                            requirePacket(packet, 12)
                            val value = ByteBuffer.wrap(packet)
                            value.position(4)
                            tighten(review.lifetime, lifetime(value.int, value.int))
                        } finally {
                            packet.fill(0)
                        }
                    }
                    if (rolledBack.isSuccess) {
                        review.lifetime = rolledBack.getOrThrow()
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
                        if (bytes.size != 72) fail(VaultFailureCode.NATIVE)
                        bytes.copyInto(pair, endIndex = pair.size)
                        requirePair(pair)
                        val value = ByteBuffer.wrap(bytes); value.position(64)
                        current.response = Response(pair, lifetime(value.int, value.int), review.roundIndex,
                            review.prefix, review.itemCount, review.canonicalBytes, review.frameCount)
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
                    // After admission the credential reply is closed, so a request refusal's
                    // cause reaches Flutter only as this coded event, as on iOS. Other failures
                    // keep the revoked close and the credential reply.
                    val code = (replied.exceptionOrNull() as? VaultFailure)?.code
                    if (code in vaultRequestRefusals.values) scheduler.main {
                        event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to current.id, "phase" to "error",
                            "result" to mapOf("code" to code!!.name.lowercase(java.util.Locale.ROOT))))
                    }
                    terminate(id) { completion(replied) }
                } else {
                    protected.cancel { cleanup ->
                        if (cleanup.isFailure) { fault = true; terminate(id) { completion(failure(VaultFailureCode.STORAGE)) } }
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
            !originalCurrent() || !live(current, response.lifetime) || metadata.countForSlot(index) == null) {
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
                                !originalCurrent() || !live(current, response.lifetime)) fail(VaultFailureCode.CANCELLED)
                            produced = parseRoundResponseFrame(packet, index, metadata, response.lifetime, scheduler.now())
                            response.lifetime = checkNotNull(produced).lifetime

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

    private fun afterFrame(current: Operation, done: () -> Unit) {
        if (current.frameRunning) current.frameDrain.add(done) else done()
    }

    @Synchronized fun displayId(id: String): String? = operation?.takeIf { it.id == id }?.response?.displayId

    @Synchronized fun cancelScan(id: String, alias: String, completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id } ?: return completion(Result.success(false))
        val stage = current.stage?.takeIf { it.alias == alias } ?: return completion(Result.success(false))
        cancelStage(current, stage) { completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(operation === current)) }
    }

    /** Resolve the captured native owner first, including a lost review-preparation reply. */
    @Synchronized fun cancelCapturedScan(id: String, alias: String, capture: ScanCaptureRecord,
        completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id && capture.source.id == id && it.capture === capture && it.captureAlias == alias }
            ?: return completion(Result.success(false))
        val stage = current.stage
        if (stage != null && stage.alias != alias) return completion(Result.success(false))
        // These existing entry points re-enter under the same monitor and capture current
        // before dispatch; their asynchronous completions check object identity again.
        if (current.terminating || current.phase == Phase.CLOSING) { terminate(current.id, completion); return }
        if (stage != null) { cancelScan(current.id, alias, completion); return }
        val review = current.review
        if (review != null) { cancelReview(current.id, review.id, completion); return }
        completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true))
    }
    @Synchronized fun cancelCamera(alias: String): Boolean {
        val current = operation ?: return false
        val stage = current.stage?.takeIf { it.alias == alias } ?: return false
        cancelStage(current, stage) {}
        return true
    }
    @Synchronized fun cancelReview(id: String, reviewId: String, completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id } ?: return completion(Result.success(false))
        val review = current.review?.takeIf { it.id == reviewId } ?: return completion(Result.success(false))
        current.phase = Phase.CLOSING
        drain({ native.conceal(review.retire) }) { cleanup ->
            protected.cancel { protectedCleanup ->
                synchronized(this) {
                    if (operation !== current || current.terminating) {
                        completion(failure(VaultFailureCode.CANCELLED)); return@synchronized
                    }
                    if (!cleanup || protectedCleanup.isFailure) fault = true
                    current.review?.erase(); current.review = null
                    current.lease?.fill(0); current.lease = null
                    if (!current.prior) {
                        erase(current); operation = null
                    }
                    else current.phase = Phase.IDLE
                    completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(operation === current))
                }
            }
        }
    }

    @Synchronized fun terminate(id: String, completion: (Result<Boolean>) -> Unit = {}) {
        val current = operation?.takeIf { it.id == id } ?: return completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(false))
        val pendingStage = current.stage
        if (pendingStage?.phase == Phase.CLOSING && current.phase != Phase.CLOSING) {
            // Adoption rejection may already be draining this exact scan.
            // Join it instead of starting a competing native.cancel future.
            pendingStage.cancelWaiters.add {
                if (operation === current) terminate(id, completion)
                else completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true))
            }
            return
        }
        if (pendingStage?.workerRunning == true && current.phase != Phase.CLOSING) {
            pendingStage.terminalWaiters.add(completion)
            return
        }
        current.cleanup.add(completion)
        if (current.terminating) return
        terminateCurrent(current)
    }

    private fun terminateCurrent(current: Operation) {
        current.phase = Phase.CLOSING
        current.terminating = true
        scheduler.main { synchronized(this) {
            if (operation !== current) return@synchronized
            endKeepAwake(current.id)
            current.stage?.let { clearCamera(it.alias) }
            afterFrame(current) { closeNativeOperation(current) }
        } }
    }

    private fun closeNativeOperation(current: Operation) {
        val terminal = current.terminal
        val scan = current.stage?.scan
        drain({ when { terminal != null -> native.terminate(terminal); scan != null -> native.cancel(scan); else -> 0 } }) { nativeClosed ->
            awaitStageWorker(current) { protected.cancel { protectedClosed ->
                synchronized(this) {
                    if (operation !== current) return@synchronized
                    if (!nativeClosed || protectedClosed.isFailure) fault = true
                    val callbacks = current.cleanup.toList()
                    val stageCallbacks = current.stage?.cancelWaiters?.toList().orEmpty()
                    val terminalCallbacks = current.stage?.terminalWaiters?.toList().orEmpty()
                    erase(current); operation = null
                    stageCallbacks.forEach { it() }
                    terminalCallbacks.forEach { it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
                    callbacks.forEach { it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
                    scheduler.main { event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to current.id,
                        "phase" to if (fault) "error" else "revoked",
                        "result" to if (fault) mapOf("code" to "storage") else emptyMap<String, Any?>())) }
                }
            } }
        }
    }
    @Synchronized fun interrupt() { operation?.let {
        if (!it.terminating) {
            if (it.stage?.phase == Phase.CLOSING && it.phase != Phase.CLOSING) terminate(it.id) {}
            else terminateCurrent(it)
        }
    } }

    private fun awaitStageWorker(current: Operation, done: () -> Unit) {
        val stage = current.stage
        if (stage?.workerRunning == true || stage?.lateCleanup == true) scheduler.timeout(20) { awaitStageWorker(current, done) }
        else done()
    }

    private fun retireLateHidden(current: Operation, stage: Stage, packet: ByteArray?, terminal: Boolean, done: () -> Unit) {
        if (packet == null) { done(); return }
        val token = try {
            if (packet.size == 176 && ByteBuffer.wrap(packet).int == 0 &&
                ByteBuffer.wrap(packet, 4, 4).int in setOf(1, 3)) {
                if (!terminal) {
                    val nextTerminal = packet.copyOfRange(72, 104)
                    val continuation = current.terminal?.contentEquals(nextTerminal) == true && current.response != null
                    current.response?.erase(); current.response = null
                    current.terminal?.fill(0); current.terminal = nextTerminal
                    current.prior = continuation
                }
                packet.copyOfRange(if (terminal) 72 else 40, if (terminal) 104 else 72)
            } else null
        } finally { packet.fill(0) }
        if (token == null) { done(); return }
        stage.lateCleanup = true
        drain({ if (terminal) native.terminate(token) else native.conceal(token) }) { closed ->
            token.fill(0); if (!closed) fault = true
            stage.lateCleanup = false
            done()
        }
    }

    private fun cancelStage(current: Operation, stage: Stage, completion: () -> Unit) {
        stage.cancelWaiters.add(completion)
        if (stage.phase == Phase.CLOSING) return
        stage.phase = Phase.CLOSING
        scheduler.main { synchronized(this) {
            if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING) return@synchronized
            endKeepAwake(current.id)
            clearCamera(stage.alias)
            drain({ native.cancel(stage.scan) }) { closed ->
                synchronized(this) {
                    if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING) return@synchronized
                    if (!closed) { fault = true; terminateCurrent(current); return@synchronized }
                    stage.nativeClosed = true
                    finishStageCancellation(current, stage)
                }
            }
        } }
    }

    private fun finishStageCancellation(current: Operation, stage: Stage) {
        if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING ||
            stage.workerRunning || stage.lateCleanup || !stage.nativeClosed) return
        if (stage.stagedFinalCandidate &&
            current.response?.lifetime?.failure(scheduler.now()) != null) {
            terminateCurrent(current)
            return
        }
        stage.erase(); current.stage = null; current.phase = Phase.IDLE
        if (current.response == null && !current.prior) {
            erase(current); operation = null
        }
        stage.cancelWaiters.toList().forEach { it() }
        stage.cancelWaiters.clear()
    }

    private fun responseReply(current: Operation): Map<String, Any?> {
        val response = current.response ?: fail(VaultFailureCode.CANCELLED)
        if (!live(current, response.lifetime)) fail(VaultFailureCode.EXPIRED)
        val displayToken = response.pair.copyOfRange(0, 32)
        val acknowledgement = response.pair.copyOfRange(32, 64)
        val packet = try { native.redisplay(displayToken, acknowledgement) }
            finally { displayToken.fill(0); acknowledgement.fill(0) }
        try {
            if (packet.size !in 13..(ResponseLimits.maximumMetadataBytes + 12)) fail(VaultFailureCode.NATIVE)
            requireStatus(packet)
            val value = ByteBuffer.wrap(packet); value.position(4)
            response.lifetime = tighten(response.lifetime, lifetime(value.int, value.int))
            val metadata = RoundResponseMetadata.parse(decodeObject(packet.copyOfRange(12, packet.size)),
                checkNotNull(current.nativeOperationId), response.roundIndex)
            if (metadata.acceptedPrefixDigest != response.prefix || metadata.itemCount != response.itemCount ||
                metadata.canonicalBytes != response.canonicalBytes || metadata.frameCount != response.frameCount ||
                response.metadata?.let { it != metadata } == true) fail(VaultFailureCode.NATIVE)
            response.metadata = metadata
            response.displayId = randomId()

            return mapOf("version" to 1, "id" to current.id, "phase" to "response", "displayId" to response.displayId,
                "frameCount" to metadata.frameCount, "coarserFrameCounts" to metadata.coarserFrameCounts,
                "repairFrameCount" to metadata.repairFrameCount,
                "lifetime" to channel(response.lifetime))
        } finally { packet.fill(0) }
    }

    private fun publishStageEvent(current: Operation, stage: Stage, phase: String, result: Map<String, Any?>) {
        val capture = stage.capture
        val key = stage.captureBinding
        if (capture != null && key != null) {
            val mailbox = capture.selectedMailbox ?: fail(VaultFailureCode.STORAGE)
            val accepted = when (phase) {
                "scanProgress" -> mailbox.progress(key, stage.unique, stage.expected, stage.lifetime)
                "scanReady" -> mailbox.ready(key, stage.unique, stage.expected, stage.lifetime)
                "error", "revoked" -> mailbox.failureIfPending(key, phase, VaultFailureCode.entries.firstOrNull {
                    it.name.lowercase(java.util.Locale.ROOT) == result["code"]
                } ?: VaultFailureCode.NATIVE)
                else -> false
            }
            if (!accepted) {
                if (mailbox.hasContractFault) capture.failCleanup()
                return
            }
            if (phase in setOf("error", "revoked")) {
                capture.close {}
                cancelStage(current, stage) {}
            }
            // Hints are optional: a closed capture retains terminal state for the passive reader.
            val debt = capture.admit(ScanCaptureDebt.MAIN, key.consumerEpoch) ?: return
            val delivery = SelectedScanHintDelivery(event, mailbox.hint(key), debt)
            scheduler.main(delivery::run)
            return
        }
        val recipient = WeakReference(this)
        val original = WeakReference(current)
        val originalStage = WeakReference(stage)
        val value = mapOf("version" to 1, "kind" to "sharedSpend", "id" to current.id, "phase" to phase, "result" to result)
        val debt = capture?.admit(ScanCaptureDebt.MAIN, capture.consumerEpoch)
        scheduler.main {
            try {
                val adapter = if (debt == null) recipient.get() else debt.promoteActor(recipient)
                adapter?.deliverStageEvent(original, originalStage, value)
            } catch (_: Throwable) { debt?.failCapture() }
            finally { debt?.close() }
        }
    }

    @Synchronized private fun deliverStageEvent(original: WeakReference<Operation>, originalStage: WeakReference<Stage>, value: Map<String, Any?>) {
        val current = original.get() ?: return
        val stage = originalStage.get() ?: return
        if (operation !== current || current.stage !== stage || current.terminating || stage.phase == Phase.CLOSING) return
        event(value)
    }

    private fun roundIndex(value: Any?): Long {
        val index = when (value) { is Int -> value.toLong(); is Long -> value; else -> fail(VaultFailureCode.NATIVE) }
        if (index !in 0..0xffff_ffffL) fail(VaultFailureCode.NATIVE)
        return index
    }

    private fun drain(action: () -> Int, done: (Boolean) -> Unit) {
        val status = runCatching(action).getOrElse { done(false); return }
        if (status == 4) scheduler.timeout(20) { drain(action, done) }
        else done(status in setOf(0, 2, 5))
    }
    private fun live(current: Operation, lifetime: AndroidQrLifetime) = retained(current, lifetime) && foreground()
    private fun retained(current: Operation, lifetime: AndroidQrLifetime) = operation === current &&
        current.phase != Phase.CLOSING && lifetime.failure(scheduler.now()) == null
    private fun lifetime(kind: Int, remainingMs: Int): AndroidQrLifetime =
        AndroidQrLifetime.capture(kind, remainingMs, scheduler.now()) ?: fail(VaultFailureCode.NATIVE)
    private fun tighten(original: AndroidQrLifetime, observed: AndroidQrLifetime): AndroidQrLifetime = when (original) {
        AndroidQrLifetime.Untimed -> if (observed is AndroidQrLifetime.Untimed) original else fail(VaultFailureCode.NATIVE)
        is AndroidQrLifetime.Timed -> if (observed is AndroidQrLifetime.Timed)
            AndroidQrLifetime.Timed(minOf(original.deadline, observed.deadline)) else fail(VaultFailureCode.NATIVE)
    }
    private fun channel(lifetime: AndroidQrLifetime): Map<String, Any> =
        lifetime.channelValue(scheduler.now()) ?: fail(VaultFailureCode.EXPIRED)
    private fun erase(current: Operation) {
        current.stage?.erase(); current.review?.erase(); current.response?.erase()
        current.terminal?.fill(0); current.lease?.fill(0)
    }
    private fun requirePacket(packet: ByteArray, size: Int) { if (packet.size != size) fail(VaultFailureCode.NATIVE); requireStatus(packet) }
    private fun requireStatus(packet: ByteArray) { if (packet.size < 4) fail(VaultFailureCode.NATIVE); val status = ByteBuffer.wrap(packet).int; if (status != 0) fail(statusCode(status)) }
    private fun requireTokenAt(bytes: ByteArray, offset: Int) {
        if ((offset until offset + 32).all { bytes[it] == 0.toByte() }) fail(VaultFailureCode.NATIVE)
    }
    private fun requireToken(token: ByteArray) {
        if (token.size != 32) fail(VaultFailureCode.NATIVE)
        requireTokenAt(token, 0)
    }
    private fun requirePair(pair: ByteArray) {
        if (pair.size != 64) fail(VaultFailureCode.NATIVE)
        requireTokenAt(pair, 0)
        requireTokenAt(pair, 32)
    }
    private fun fail(code: VaultFailureCode): Nothing = throw VaultFailure(code)
    private fun <T> failure(code: VaultFailureCode): Result<T> = Result.failure(VaultFailure(code))
    private fun statusCode(status: Int): VaultFailureCode = vaultRequestRefusals[status] ?: when (status) {
        9 -> { fault = true; VaultFailureCode.STORAGE }
        4 -> VaultFailureCode.BUSY
        5 -> VaultFailureCode.EXPIRED
        else -> VaultFailureCode.NATIVE
    }
    private fun decodeObject(bytes: ByteArray): Map<String, Any?> = try {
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
    private fun randomId(): String = ByteArray(32).also(SecureRandom()::nextBytes).hex()
    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
}

/** Closed public schema; private openings stay inside the Rust owner. */
private fun validateShieldedInputAddressSource(input: Map<*, *>): Boolean =
    input["pool"] in setOf("sapling", "orchard", "ironwood") &&
    input["address_source"] in setOf("standard", "one_time", "refund") &&
        (input["address_source"] == "standard" ||
            (input["pool"] == "ironwood" && input["authorization"] == "required"))

private fun validateOpaqueZeroOutputs(value: Any?): Boolean {
    val outputs = value as? List<*> ?: return false
    if (outputs.size > 2) return false
    var previousPool = -1
    for (raw in outputs) {
        val item = raw as? Map<*, *> ?: return false
        if (item.keys != setOf("pool", "count")) return false
        val pool = when (item["pool"]) {
            "orchard" -> 0
            "ironwood" -> 1
            else -> return false
        }
        val count = when (val count = item["count"]) {
            is Int -> count.toLong()
            is Long -> count
            else -> return false
        }
        if (pool <= previousPool || count !in 1..0xffff_ffffL) return false
        previousPool = pool
    }
    return true
}

internal fun validSigningRoundReview(
    root: Map<String, Any?>,
    expectedBinding: String,
    selectedNetwork: () -> String = { VaultNetwork.selected().label },
): Boolean {
    val money = 2_100_000_000_000_000L
    fun uint(value: Any?, max: Long = money): Long? = when (value) {
        is Int -> value.toLong().takeIf { it in 0..max }
        is Long -> value.takeIf { it in 0..max }
        else -> null
    }
    fun digest(value: Any?, bytes: Int = 32) = value is String && value.length == bytes * 2 && value.all { it in "0123456789abcdef" }
    fun obj(value: Any?): Map<*, *>? = value as? Map<*, *>
    fun objects(value: Any?, max: Int): List<Map<*, *>>? {
        val list = value as? List<*> ?: return null
        if (list.size > max || list.any { it !is Map<*, *> }) return null
        return list.map { it as Map<*, *> }
    }
    val fields = setOf("schema_version", "profile", "purpose", "operation_id", "manifest_digest", "round_index", "roundCount", "first_ordinal", "end_ordinal",
        "expected_prefix_digest", "projected_prefix_digest", "final_round", "review_binding", "projected_response_geometry", "content")
    if (root.keys != fields || uint(root["schema_version"]) != 2L || root["profile"] != "signing_round_v1" || root["review_binding"] != expectedBinding ||
        listOf("operation_id", "manifest_digest", "projected_prefix_digest", "review_binding").any { !digest(root[it]) } || root["final_round"] !is Boolean) return false
    val round = uint(root["round_index"], 0xffff_ffffL) ?: return false
    val roundCount = uint(root["roundCount"], 0xffff_ffffL) ?: return false
    if (roundCount == 0L || round >= roundCount || root["final_round"] != (round + 1L == roundCount)) return false
    val first = uint(root["first_ordinal"], 0xffff_ffffL) ?: return false
    val end = uint(root["end_ordinal"], 0xffff_ffffL) ?: return false
    if (end - first !in 1..ResponseLimits.maximumMembers.toLong() || if (round == 0L) root["expected_prefix_digest"] != null else !digest(root["expected_prefix_digest"])) return false
    val geometry = obj(root["projected_response_geometry"]) ?: return false
    if (geometry.keys != setOf("canonical_bytes", "fragment_count", "max_qr_side", "qr_payload_bytes") ||
        uint(geometry["canonical_bytes"], ResponseLimits.maximumEnvelopeBytes.toLong()) !in 1..ResponseLimits.maximumEnvelopeBytes.toLong() ||
        uint(geometry["fragment_count"], ResponseLimits.maximumFrames.toLong()) !in 1..ResponseLimits.maximumFrames.toLong() ||
        geometry["max_qr_side"] != null || geometry["qr_payload_bytes"] != null) return false
    val content = obj(root["content"]) ?: return false
    if (root["purpose"] == "pq_transparent") {
        return roundCount == 1L && first == 0L && end == 1L && content.keys == setOf(
            "network", "account_commitment", "expiry_height", "input_kind", "input_zat",
            "action", "headline_zat", "recipient_count", "fee_zat", "fee_above_standard",
            "change_index_unusual", "total_leaving_zat", "kept_zat", "outputs",
        )
    }
    val members = objects(content["members"], ResponseLimits.maximumMembers) ?: return false
    val memberFields = if (root["purpose"] == "payment") setOf("global_ordinal", "review", "change_index_unusual")
        else setOf("global_ordinal", "review")
    if (members.size.toLong() != end - first || members.withIndex().any { (i, member) ->
        member.keys != memberFields || uint(member["global_ordinal"], 0xffff_ffffL) != first + i || obj(member["review"]) == null
    }) return false
    when (root["purpose"]) {
        "payment" -> {
            // Preserve the native mixed/unknown-network refusal independently of UI titles.
            if (members.map { obj(it["review"])?.get("network") }.toSet().singleOrNull()
                !in setOf("mainnet", "testnet")) return false
            if (members.any { member ->
                val review = obj(member["review"]) ?: return false
                val inputs = objects(review["inputs"], 128) ?: return false
                member["change_index_unusual"] !is Boolean || review["fee_above_standard"] !is Boolean ||
                    review["change_index_unusual"] !is Boolean || !validateOpaqueZeroOutputs(review["opaque_zero_outputs"]) ||
                    inputs.any { !validateShieldedInputAddressSource(it) }
            }) return false
            if (content.keys != setOf("fee_zat", "fee_above_standard", "change_index_unusual", "total_leaving_zat", "pools", "verified_intermediates", "members") || uint(content["fee_zat"]) == null || uint(content["total_leaving_zat"]) == null) return false
            if (content["change_index_unusual"] !is Boolean) return false
            if (content["fee_above_standard"] !is Boolean || content["fee_above_standard"] !=
                members.any { obj(it["review"])?.get("fee_above_standard") == true }) return false
            val pools = objects(content["pools"], 4) ?: return false
            if (pools.isEmpty() || pools.any { pool -> pool.keys != setOf("pool", "input_zat", "owned_output_zat", "external_output_zat", "net_zat") ||
                pool["pool"] !in setOf("transparent", "sapling", "orchard", "ironwood") || listOf("input_zat", "owned_output_zat", "external_output_zat").any { uint(pool[it]) == null } || (pool["net_zat"] as? String)?.toLongOrNull() == null
            }) return false
            val hasSapling = members.any { member ->
                val inputs = obj(member["review"])?.get("inputs") as? List<*> ?: return false
                inputs.any { (it as? Map<*, *>)?.get("pool") == "sapling" }
            }
            val poolNames = pools.map { it["pool"] }
            if (hasSapling) {
                if (pools.size != 4 || poolNames.toSet() != setOf("transparent", "sapling", "orchard", "ironwood")) return false
            } else if (pools.size > 3 || "sapling" in poolNames) return false
            val intermediates = objects(content["verified_intermediates"], 64) ?: return false
            return intermediates.all { it.keys == setOf("parent_ordinal", "pool", "action_index", "value_zat") &&
                uint(it["parent_ordinal"], 0xffff_ffffL) != null && uint(it["action_index"], 0xffff_ffffL) != null && uint(it["value_zat"]) != null && it["pool"] in setOf("transparent", "sapling", "orchard", "ironwood") }
        }
        "voting_delegation" -> {
            if (content.keys != setOf("round_id", "round_name", "snapshot_height", "hotkey_address", "hotkey_receiver", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "members") || !digest(content["round_id"]) || !digest(content["hotkey_receiver"], 43)) return false
            val title = content["round_name"] as? String ?: return false
            if (title.toByteArray(Charsets.UTF_8).size !in 1..384 || title.any { c ->
                c in charArrayOf('\u0000', '\n', '\u000b', '\u000c', '\r', '\u0085', '\u061c', '\u200e', '\u200f', '\u2028', '\u2029') || c in '\u202a'..'\u202e' || c in '\u2066'..'\u2069'
            }) return false
            val snapshot = uint(content["snapshot_height"], 0xffff_ffffL) ?: return false
            val address = content["hotkey_address"] as? String ?: return false
            if (address.isEmpty() || address.toByteArray(Charsets.UTF_8).size > 128) return false
            val raw = uint(content["raw_amount_zat"]) ?: return false
            val delegated = uint(content["delegated_amount_zat"]) ?: return false
            val ballots = uint(content["ballot_count"], 168_000_000) ?: return false
            if (ballots == 0L || delegated != ballots * 12_500_000) return false
            val memberFields = setOf("schema_version", "request_id", "request_digest", "review_hash", "network", "account_commitment", "consensus_branch_id", "round_id", "round_name", "snapshot_height", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "hotkey_address", "hotkey_receiver", "effect_hash", "shielded_sighash", "context_digest", "required_signatures")
            val network = selectedNetwork()
            if (network !in setOf("mainnet", "testnet")) return false
            var account: Any? = null
            var branch: Long? = null
            var rawSum = 0L; var delegatedSum = 0L; var ballotSum = 0L
            for (envelope in members) {
                val member = obj(envelope["review"]) ?: return false
                if (member.keys != memberFields || uint(member["schema_version"]) != 2L || member["network"] != network ||
                    listOf("request_id", "request_digest", "review_hash", "account_commitment", "round_id", "effect_hash", "shielded_sighash", "context_digest").any { !digest(member[it]) } ||
                    member["round_id"] != content["round_id"] || member["round_name"] != title || uint(member["snapshot_height"], 0xffff_ffffL) != snapshot || member["hotkey_address"] != address || member["hotkey_receiver"] != content["hotkey_receiver"]) return false
                val nextBranch = uint(member["consensus_branch_id"], 0xffff_ffffL) ?: return false
                if (account != null && account != member["account_commitment"] || branch != null && branch != nextBranch) return false
                account = member["account_commitment"]; branch = nextBranch
                val memberRaw = uint(member["raw_amount_zat"]) ?: return false
                val memberDelegated = uint(member["delegated_amount_zat"]) ?: return false
                val memberBallots = uint(member["ballot_count"], 168_000_000) ?: return false
                if (memberBallots == 0L || memberRaw / 12_500_000 != memberBallots || memberDelegated != memberBallots * 12_500_000) return false
                val signatures = objects(member["required_signatures"], 1) ?: return false
                if (signatures.size != 1 || signatures[0].keys != setOf("pool", "action_index") || signatures[0]["pool"] != "ironwood" || uint(signatures[0]["action_index"]) != 0L) return false
                // At most 64 bounded amounts fit Long; require the monetary
                // ceiling before every retained aggregate addition.
                if (rawSum > money - memberRaw || delegatedSum > money - memberDelegated || ballotSum > 168_000_000 - memberBallots) return false
                rawSum += memberRaw; delegatedSum += memberDelegated; ballotSum += memberBallots
            }
            return rawSum == raw && delegatedSum == delegated && ballotSum == ballots
        }
        else -> return false
    }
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
