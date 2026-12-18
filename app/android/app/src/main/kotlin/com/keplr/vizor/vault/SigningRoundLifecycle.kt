package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.lang.ref.WeakReference

/**
 * Owns intake, prepared review handoff and termination for one adapter.
 * Synchronized entry points and worker callbacks use the same instance monitor
 * as approval and frame delivery, including when cancellation joins a pending frame.
 */
internal sealed class SigningRoundLifecycle(
    scheduler: VaultScheduler,
    native: SigningRoundNative,
    protected val protectedAccess: SharedSpendProtectedAccess,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    protected val event: (Map<String, Any?>) -> Unit,
    jsonDecoder: ((ByteArray) -> Map<String, Any?>)?,
    private val beginKeepAwake: (String) -> Boolean,
    private val endKeepAwake: (String) -> Unit,
    private val preparationAdmission: () -> Unit,
    private val ownerRetained: (String, Boolean) -> Boolean,
) : SigningRoundPackets(scheduler, native, jsonDecoder) {
    protected class Response(
        val pair: ByteArray, val requestDigest: String, val reviewBinding: String,
        val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        var displayId: String? = null
        var metadata: RoundResponseMetadata? = null
        fun erase() { pair.fill(0); displayId = null; metadata = null }
    }
    protected class AbortedScan(
        val id: String, val alias: String, val response: Response,
        val capture: ScanCaptureRecord?, val ownerCurrent: () -> Boolean,
    )
    protected class Operation(var id: String) {
        var capture: ScanCaptureRecord? = null
        var captureAlias: String? = null
        var nativeOperationId: String? = null
        var unifiedAlias: String? = null
        var stage: Stage? = null
        var review: Review? = null
        var response: Response? = null
        var handoff: CommittedHandoff? = null
        var abortedScan: AbortedScan? = null
        var exactCandidateCleanup: ByteArray? = null
        var terminal: ByteArray? = null
        var phase = Phase.IDLE
        var terminating = false
        var frameRunning = false
        val frameDrain = mutableListOf<() -> Unit>()
        var lease: ByteArray? = null
        val cleanup = mutableListOf<(Result<Boolean>) -> Unit>()
        var cleanupWatch: SigningCleanupWatch? = null
    }
    protected var operation: Operation? = null
        private set
    @Volatile private var fault = false
    protected final override fun latchCleanupFault() { fault = true }
    // Observe one coherent state without lending the mutable operation or any native tokens.
    class Observation(
        val id: String, val phase: String, val stagePhase: String?, val frameRunning: Boolean,
        val reviewPresent: Boolean, val responsePresent: Boolean, val displayId: String?, val frameCount: Int?,
    )

    @Synchronized fun observationForTest(): Observation? = operation?.let { current ->
        val response = current.response
        Observation(current.id, current.phase.name, current.stage?.phase?.name, current.frameRunning,
            current.review != null, response != null, response?.displayId, response?.metadata?.frameCount)
    }

    // Read through the observer's native entry point, outside the app's fault counters.
    @Synchronized fun reviewForTest(reader: SigningRoundNative): Map<String, Any?> {
        val review = checkNotNull(operation?.review)
        val handle = review.handle.copyOf()
        try {
            val packet = reader.review(handle)
            try {
                check(packet.size in 69..(ResponseLimits.maximumReviewBytes + 68))
                check(ByteBuffer.wrap(packet).int == 0)
                check(handle.indices.all { packet[it + 4] == handle[it] })
                check(review.binding.indices.all { packet[it + 36] == review.binding[it] })
                return decodeObject(packet.copyOfRange(68, packet.size))
            } finally { packet.fill(0) }
        } finally { handle.fill(0) }
    }

    // Only a settled review or published display can request grace. Rust
    // checks the selection, deadline and actual response proof-key set.
    @Synchronized fun hasSigningDisplay(id: String): Boolean = operation?.let {
        !fault && it.id == id && !it.terminating && it.stage == null && retained(it) &&
            (it.phase == Phase.REVIEW && it.review != null ||
                it.phase == Phase.IDLE && it.response?.displayId != null)
    } == true

    val hasOwner get() = synchronized(this) { operation != null }
    val hasCleanupFault get() = synchronized(this) { fault }
    /** Cleanup passed its notice deadline and is still draining; never a cleanup result. */
    val cleanupOverdue get() = synchronized(this) { operation?.cleanupWatch?.overdue == true }
    fun owns(id: String) = synchronized(this) { operation?.id == id }
    @Synchronized fun scanCleanupOwner(id: String, alias: String): String? = operation?.let { current ->
        if ((current.id == id && current.stage?.alias == alias) ||
            current.handoff?.let { it.originalId == id && it.alias == alias } == true) current.id else null
    }
    @Synchronized fun ownsStage(id: String, alias: String) = operation?.let {
        it.id == id && it.phase != Phase.CLOSING && it.stage?.let { stage -> stage.alias == alias && stage.phase != Phase.CLOSING } == true
    } == true

    @Synchronized fun presentationReady(id: String, alias: String): Boolean = operation?.let {
        it.id == id && it.unifiedAlias == alias && it.phase == Phase.REVIEW && it.stage == null &&
            it.review?.let { review -> live(it) } == true
    } == true

    @Synchronized fun start(id: String): Result<SharedSpendAdoption> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        val current = operation ?: Operation(id).also { operation = it }
        if (current.id != id || current.stage != null || current.review != null || current.frameRunning || current.phase == Phase.CLOSING) {
            fail(VaultFailureCode.BUSY)
        }
        current.abortedScan = null
        val packet = native.begin()
        val (scan, replacementCandidate) = try {
            if (packet.size != 48) { latchCleanupFault(); fail(VaultFailureCode.STORAGE) }
            val value = ByteBuffer.wrap(packet)
            val status = value.int
            if (status != 0) {
                val code = if ((4 until packet.size).any { packet[it] != 0.toByte() }) VaultFailureCode.STORAGE
                    else roundBeginFailure(status)
                throw statusFailure(status, code)
            }
            val token = ByteArray(32).also(value::get)
            val unique = value.int
            val expected = value.int
            val beginState = value.int
            if (token.all { it == 0.toByte() } || unique != 0 || expected != 0 || beginState !in setOf(0, 4)) {
                token.fill(0)
                latchCleanupFault()
                fail(VaultFailureCode.STORAGE)
            }
            token to (beginState == 4)
        } catch (error: Exception) {
            if (current.terminal == null && current.response == null) operation = null
            throw error
        } finally { packet.fill(0) }
        if (replacementCandidate && current.response == null) {
            val released = runCatching { native.cancel(scan) in releasedStatuses }.getOrDefault(false)
            scan.fill(0)
            if (!released) fault = true
            if (current.terminal == null && current.response == null) operation = null
            fail(if (released) VaultFailureCode.NATIVE else VaultFailureCode.STORAGE)
        }
        current.handoff?.erase(); current.handoff = null
        current.unifiedAlias = null
        val alias = randomId()
        val stage = Stage(alias, scan, replacementCandidate)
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

        SharedSpendAdoption(alias, replacementCandidate)
    }

    @Synchronized fun ownsCamera(alias: String): Boolean = operation?.stage?.alias == alias

    @Synchronized fun attachCapture(id: String, alias: String, capture: ScanCaptureRecord): Boolean {
        val current = operation?.takeIf { it.id == id } ?: return false
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.SCANNING } ?: return false
        if (stage.capture != null || capture.source.admission.handle != alias) return false
        stage.capture = capture
        current.capture = capture; current.captureAlias = alias
        return true
    }

    @Synchronized fun rejectUnified(scan: ByteArray) {
        if (runCatching { native.cancel(scan) }.getOrNull() !in releasedStatuses) fault = true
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
            SelectedScanTransportBounds.ROUND,
        ) }
        catch (failure: Exception) { rejectUnified(first.scan); throw failure }
        val stage = Stage(alias, first.scan.copyOf(), false).also {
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

            SharedSpendAdoption(alias, false)
        } catch (failure: Exception) {
            if ((failure as? VaultFailure)?.code == VaultFailureCode.STORAGE) fault = true
            cancelStage(current, stage) {}
            throw failure
        }
    }
    @Synchronized fun allowsCamera(alias: String): Boolean = operation?.let {
        it.stage?.let { stage -> stage.alias == alias && stage.phase == Phase.SCANNING && live(it) }
    } == true
    /** The final frame may land as transient inactivity begins; stopping its camera needs no foreground. */
    @Synchronized fun allowsStopped(alias: String): Boolean = operation?.let {
        it.stage?.let { stage -> stage.alias == alias && stage.phase == Phase.STOPPING && retained(it) }
    } == true

    /** Reacquire scanning keep-awake or resume retained preparation after transient inactivity. */
    fun restoreKeepAwake() {
        val resume = synchronized(this) {
            val current = operation ?: return
            val stage = current.stage ?: return
            if (!fault && stage.phase == Phase.SCANNING && live(current)) beginKeepAwake(current.id)
            if (fault || !live(current) || stage.phase != Phase.PREPARING) null else stage.resumePreparation.also {
                if (it != null) {
                    stage.resumePreparation = null; stage.deferredPayload = null; stage.deferredCompletion = null
                    stage.workerRunning = true
                }
            }
        }
        // Admission and worker exchanges must happen outside the owner monitor.
        resume?.invoke()
    }

    @Synchronized fun scanFrame(alias: String, fragment: ByteArray): Result<SharedSpendScanProgress> = runCatching {
        val current = operation ?: fail(VaultFailureCode.CANCELLED)
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.SCANNING }
            ?: fail(VaultFailureCode.CANCELLED)
        // Transient inactivity closes frame intake without retiring the stage.
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        if (!live(current)) fail(VaultFailureCode.EXPIRED)
        val packet = native.frame(stage.scan, fragment)
        try {
            if (packet.size != 48) fail(VaultFailureCode.NATIVE)
            val value = ByteBuffer.wrap(packet)
            val status = value.int
            if (status !in roundProgressStatuses) throw statusFailure(status)
            val scan = ByteArray(32).also(value::get)
            val matches = scan.contentEquals(stage.scan); scan.fill(0)
            val unique = value.int; val expected = value.int
            val state = value.int
            if (!matches || unique !in 0..ResponseLimits.requestUniqueFragments ||
                expected !in 0..ResponseLimits.requestSourceParts ||
                state !in 1..3 ||
                (state == 3) != (status == 0)) fail(VaultFailureCode.NATIVE)
            // Rust already consumed this frame. Inactivity that began meanwhile
            // must not discard its result; the original ownership still applies.
            if (operation !== current || current.stage !== stage || !retained(current)) fail(VaultFailureCode.CANCELLED)
            stage.unique = unique; stage.expected = expected
            if (state == 3) stage.phase = Phase.STOPPING
            else publishStageEvent(current, stage, "scanProgress", mapOf(
                "uniqueFragments" to unique, "expectedFragments" to expected,
            ))
            SharedSpendScanProgress(state == 3, unique, expected)
        } finally { packet.fill(0) }
    }.onFailure { error ->
        val current = operation
        val stage = current?.stage?.takeIf { it.alias == alias }
        if ((error as? VaultFailure)?.code != VaultFailureCode.INACTIVE &&
            current != null && stage != null && !current.terminating &&
            current.phase != Phase.CLOSING && stage.phase != Phase.CLOSING) publishStageEvent(current, stage, "error",
                ((error as? VaultFailure) ?: VaultFailure(VaultFailureCode.NATIVE)).signingErrorResult())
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
            requirePacket(packet, 36)
            stage.hidden = packet.copyOfRange(4, 36).also(::requireToken)
            stage.phase = Phase.STOPPED
            clearCamera(stage.alias)
            if (publish) publishStageEvent(current, stage, "scanReady", mapOf(
                "handle" to stage.alias,
            ))
        } finally { packet.fill(0) }
    }

    fun acknowledgeHidden(id: String, alias: String, completion: (Result<Map<String, Any?>>) -> Unit) =
        acknowledgeHidden(id, alias, { true }, completion)

    @Synchronized fun acknowledgeHidden(id: String, alias: String, ownerCurrent: () -> Boolean,
        completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return completion(failure(VaultFailureCode.CANCELLED))
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.STOPPED }
            ?: return completion(failure(VaultFailureCode.CANCELLED))
        if (stage.capture?.closedAndDrained == false) return completion(failure(VaultFailureCode.STORAGE))
        if (!retained(current)) return completion(failure(VaultFailureCode.CANCELLED))
        endKeepAwake(id)
        stage.ownerCurrent = ownerCurrent
        stage.phase = Phase.PREPARING
        stage.workerRunning = true
        val previousNativeId = current.nativeOperationId
        scheduler.worker {
            val prepared = runCatching { prepareReview(id, previousNativeId, stage) }
            scheduler.main { preparedReadReady(current, stage, id, prepared, ownerCurrent, completion) }
        }
    }

    private fun preparedReadReady(current: Operation, stage: Stage, id: String,
        prepared: Result<PreparedReview>, ownerCurrent: () -> Boolean,
        completion: (Result<Map<String, Any?>>) -> Unit) {
        val admission = runCatching {
            if (prepared.isSuccess && foreground()) preparationAdmission()
        }
        val owner = runCatching { ownerCurrent() }.getOrDefault(false)
        synchronized(this) {
            val ready = prepared.getOrNull()
            if (prepared.isFailure || !owner || admission.isFailure || !preparationCurrent(current, stage)) {
                if ((!owner || admission.isFailure) && operation === current && !current.terminating) terminateCurrent(current)
                failPreparation(current, stage, ready,
                    prepared.exceptionOrNull() ?: admission.exceptionOrNull() ?: VaultFailure(VaultFailureCode.CANCELLED),
                    completion)
            } else if (!foreground()) {
                deferPreparation(stage, ready!!, completion) {
                    preparedReadReady(current, stage, id, prepared, ownerCurrent, completion)
                }
            } else if (ready!!.outcome == 2) {
                stage.workerRunning = false
                val result = runCatching {
                    val held = current.response ?: fail(VaultFailureCode.NATIVE)
                    if (!held.pair.contentEquals(ready.pair)) fail(VaultFailureCode.NATIVE)
                    current.phase = Phase.IDLE
                    responseReply(current) + mapOf("outcome" to "replay", "ownerId" to current.id)
                }
                ready.erase()
                if (result.isSuccess) finishPreparedDelivery(current, stage, id, result, completion)
                else failPreparation(current, stage, null, result.exceptionOrNull()!!, completion)
            } else {
                scheduler.worker {
                    val ownerAtEntry = runCatching { ownerCurrent() }.getOrDefault(false)
                    val enter = synchronized(this) {
                        if (ownerAtEntry && foreground() && preparationCurrent(current, stage)) {
                            stage.commitStarted = true
                            true
                        } else false
                    }
                    if (!enter) scheduler.main {
                        preparedReadReady(current, stage, id, prepared, ownerCurrent, completion)
                    } else {
                        val committed = runCatching { commitReview(ready) }
                        scheduler.main {
                            preparedCommitReady(current, stage, id, ready, committed, ownerCurrent, completion)
                        }
                    }
                }
            }
        }
    }

    private fun preparedCommitReady(current: Operation, stage: Stage, id: String, ready: PreparedReview,
        committed: Result<Unit>, ownerCurrent: () -> Boolean,
        completion: (Result<Map<String, Any?>>) -> Unit) {
        val admission = runCatching {
            if (committed.isSuccess && foreground()) preparationAdmission()
        }
        val owner = runCatching { ownerCurrent() }.getOrDefault(false)
        synchronized(this) {
            if (committed.isFailure || !owner || admission.isFailure || !preparationCurrent(current, stage)) {
                if ((!owner || admission.isFailure) && operation === current && !current.terminating) terminateCurrent(current)
                failPreparation(current, stage, ready,
                    committed.exceptionOrNull() ?: admission.exceptionOrNull() ?: VaultFailure(VaultFailureCode.CANCELLED),
                    completion)
            } else if (!foreground()) {
                deferPreparation(stage, ready, completion) {
                    preparedCommitReady(current, stage, id, ready, committed, ownerCurrent, completion)
                }
            } else {
                // Every alias, review field and reply allocation already exists.
                val review = checkNotNull(ready.review)
                current.nativeOperationId = ready.nativeId
                current.id = ready.ownerId
                current.response?.erase(); current.response = null
                current.terminal?.fill(0); current.terminal = ready.terminal
                current.review = review
                current.phase = Phase.REVIEW
                current.handoff?.erase(); current.handoff = ready.handoff
                ready.candidate.fill(0); ready.pair.fill(0)
                stage.workerRunning = false
                finishPreparedDelivery(current, stage, id, Result.success(checkNotNull(ready.reply)), completion)
            }
        }
    }

    private fun deferPreparation(stage: Stage, ready: PreparedReview,
        completion: (Result<Map<String, Any?>>) -> Unit, resume: () -> Unit) {
        stage.workerRunning = false
        stage.deferredPayload = ready
        stage.resumePreparation = resume
        stage.deferredCompletion = completion
    }

    private fun preparationCurrent(current: Operation, stage: Stage) =
        !fault && operation === current && current.stage === stage && retained(current) &&
            stage.phase == Phase.PREPARING && !current.terminating

    private fun abortCandidate(candidate: ByteArray, completion: (Result<Boolean>) -> Unit) {
        scheduler.worker {
            val settled = runCatching {
                val packet = native.abortPrepared(candidate) ?: fail(VaultFailureCode.NATIVE)
                try {
                    if (packet.size != 8) fail(VaultFailureCode.NATIVE)
                    val input = ByteBuffer.wrap(packet)
                    val status = input.int
                    val retained = input.int
                    if (status != 0 && retained != 0) fail(VaultFailureCode.NATIVE)
                    if (status == VaultStatusCode.PENDING) null else {
                        requireStatus(packet)
                        if (retained !in 0..1) fail(VaultFailureCode.NATIVE)
                        retained == 1
                    }
                } finally { packet.fill(0) }
            }
            scheduler.main {
                if (settled.isSuccess && settled.getOrNull() == null) {
                    scheduler.timeout(20) { abortCandidate(candidate, completion) }
                } else completion(settled.map { checkNotNull(it) })
            }
        }
    }

    private fun failPreparation(current: Operation, stage: Stage, prepared: PreparedReview?,
        error: Throwable, completion: (Result<Map<String, Any?>>) -> Unit) {
        val candidate = stage.candidate
        if (candidate == null) {
            prepared?.erase()
            stage.workerRunning = false
            if (current.phase == Phase.CLOSING || operation !== current) {
                completion(failure(VaultFailureCode.CANCELLED))
            } else cancelStage(current, stage) { completion(Result.failure(error)) }
            return
        }
        stage.intakeCleanupStarted = true
        abortCandidate(candidate) { aborted ->
            synchronized(this) {
                prepared?.erase()
                stage.workerRunning = false
                if (operation !== current || current.phase == Phase.CLOSING) {
                    completion(failure(VaultFailureCode.CANCELLED))
                    return@synchronized
                }
                if (aborted.isFailure) {
                    fault = true
                    terminateCurrent(current)
                    completion(failure(VaultFailureCode.STORAGE))
                } else if (aborted.getOrThrow()) {
                    stage.nativeClosed = true
                    finishStageCancellation(current, stage)
                    completion(Result.failure(error))
                } else if (stage.commitStarted || current.response == null) {
                    // A committed-but-undelivered owner cannot be rolled back.
                    erase(current); operation = null
                    stage.cancelWaiters.toList().forEach { it() }
                    stage.terminalWaiters.toList().forEach { it(Result.success(true)) }
                    completion(Result.failure(error))
                } else {
                    fault = true
                    terminateCurrent(current)
                    completion(failure(VaultFailureCode.STORAGE))
                }
            }
        }
    }

    private fun finishPreparedDelivery(current: Operation, stage: Stage, originalId: String,
        result: Result<Map<String, Any?>>, completion: (Result<Map<String, Any?>>) -> Unit) {
        val queued = stage.terminalWaiters
        stage.erase(); current.stage = null
        try { completion(result) } catch (error: Throwable) {
            current.handoff?.let { current.exactCandidateCleanup = it.candidate }
            terminateCurrent(current)
            if (error !is Exception) throw error
        }
        var index = 0
        while (index < queued.size) {
            val waiter = queued[index++]
            if (current.id != originalId) waiter(Result.success(false)) else terminate(originalId, waiter)
        }
        settleCleanupWatchIfIdle(current)
    }

    protected fun afterFrame(current: Operation, done: () -> Unit) {
        if (current.frameRunning) current.frameDrain.add(done) else done()
    }

    private fun retainedAbortAssociation(current: Operation, id: String, alias: String,
        ownerCurrent: () -> Boolean): Boolean {
        val aborted = current.abortedScan ?: return false
        val associated = operation === current && current.id == id && current.stage == null &&
            !current.terminating && current.phase == Phase.IDLE && current.response === aborted.response &&
            current.capture === aborted.capture && runCatching { aborted.ownerCurrent() }.getOrDefault(false)
        if (!associated) current.abortedScan = null
        if (!associated || aborted.id != id || aborted.alias != alias) return false
        val callerCurrent = runCatching(ownerCurrent).getOrDefault(false)
        if (!callerCurrent) current.abortedScan = null
        return callerCurrent
    }

    /** A successful native receipt may wait for capture cleanup before channel delivery. */
    @Synchronized fun reconcileScanCancellation(id: String, alias: String, outcome: SigningScanCancelOutcome,
        ownerCurrent: () -> Boolean): Result<SigningScanCancelOutcome> {
        if (fault) return failure(VaultFailureCode.STORAGE)
        val current = operation?.takeIf { it.id == id }
        val retained = outcome.retained && current != null && retainedAbortAssociation(current, id, alias, ownerCurrent)
        return Result.success(outcome.copy(retained = retained))
    }

    @Synchronized fun cancelScan(id: String, alias: String,
        ownerCurrent: () -> Boolean = { true }, completion: (Result<SigningScanCancelOutcome>) -> Unit) {
        if (fault) { completion(failure(VaultFailureCode.STORAGE)); return }
        val held = operation
        val handoff = held?.handoff?.takeIf { it.originalId == id && it.alias == alias }
        if (held != null && handoff != null && held.stage == null) {
            if (!held.terminating) held.exactCandidateCleanup = handoff.candidate
            held.abortedScan = null
            held.cleanup.add { completion(it.map { SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, false) }) }
            terminateCurrent(held)
            return
        }
        val current = operation?.takeIf { it.id == id }
            ?: return completion(Result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false)))
        val stage = current.stage?.takeIf { it.alias == alias }
        if (stage == null) {
            val retained = retainedAbortAssociation(current, id, alias, ownerCurrent)
            completion(Result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, retained)))
            return
        }
        stage.ownerCurrent = ownerCurrent
        cancelStage(current, stage) {
            // Let deferred preparation and terminal callbacks settle before a
            // successful retention reply can escape to the channel join.
            scheduler.main { synchronized(this) {
                fun complete() {
                    if (fault) { completion(failure(VaultFailureCode.STORAGE)); return }
                    val response = current.response
                    val retained = operation === current && !current.terminating &&
                        current.stage == null && current.phase == Phase.IDLE && response != null
                    if (retained && !runCatching(ownerCurrent).getOrDefault(false)) {
                        current.abortedScan = null
                        terminate(current.id) { completion(failure(VaultFailureCode.STORAGE)) }
                        return
                    }
                    val exactRetained = retained && retainedAbortAssociation(current, id, alias, ownerCurrent)
                    completion(Result.success(SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, exactRetained)))
                }
                if (operation === current && current.terminating) current.cleanup.add { complete() }
                else complete()
            } }
        }
    }

    /** Resolve the captured native owner first, including a lost review-preparation reply. */
    @Synchronized fun cancelCapturedScan(id: String, alias: String, capture: ScanCaptureRecord,
        ownerCurrent: () -> Boolean = { true }, completion: (Result<SigningScanCancelOutcome>) -> Unit) {
        if (fault) { completion(failure(VaultFailureCode.STORAGE)); return }
        if (operation?.handoff?.let { it.originalId == id && it.alias == alias } == true &&
            capture.source.id == id &&
            (capture.source.admission.handle == alias || capture.selectedBinding?.handle == alias) &&
            operation?.capture === capture) {
            cancelScan(id, alias, ownerCurrent, completion)
            return
        }
        val current = operation?.takeIf { it.id == id && capture.source.id == id && it.capture === capture && it.captureAlias == alias }
            ?: return completion(Result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false)))
        val stage = current.stage
        if (stage != null && stage.alias != alias) return completion(Result.success(SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, false)))
        // These existing entry points re-enter under the same monitor and capture current
        // before dispatch; their asynchronous completions check object identity again.
        if (current.terminating || current.phase == Phase.CLOSING) {
            terminate(current.id) { completion(it.map { SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, false) }) }; return
        }
        if (stage != null) { cancelScan(current.id, alias, ownerCurrent, completion); return }
        val review = current.review
        if (review != null) {
            terminate(current.id) { completion(it.map { SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, false) }) }; return
        }
        cancelScan(current.id, alias, ownerCurrent, completion)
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
        watchCleanup(current)
        drain({ native.conceal(review.retire) }) { cleanup ->
            protectedAccess.cancel { protectedCleanup ->
                synchronized(this) {
                    if (operation !== current || current.terminating) {
                        completion(failure(VaultFailureCode.CANCELLED)); return@synchronized
                    }
                    if (!cleanup || protectedCleanup.isFailure) fault = true
                    current.review?.erase(); current.review = null
                    current.lease?.fill(0); current.lease = null
                    erase(current); operation = null
                    completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(operation === current))
                }
            }
        }
    }

    @Synchronized fun terminate(id: String, completion: (Result<Boolean>) -> Unit = {}) {
        val current = operation?.takeIf { it.id == id } ?: return completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(false))
        // Every caller that joins below waits on this one bounded notice.
        watchCleanup(current)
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
        if (current.terminating) return
        current.abortedScan = null
        current.phase = Phase.CLOSING
        current.terminating = true
        watchCleanup(current)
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
        fun settled(nativeClosed: Boolean) {
            awaitStageWorker(current) { protectedAccess.cancel { protectedClosed ->
                synchronized(this) {
                    if (operation !== current) return@synchronized
                    if (!nativeClosed || protectedClosed.isFailure) fault = true
                    val callbacks = current.cleanup.toList()
                    val stageCallbacks = current.stage?.cancelWaiters?.toList().orEmpty()
                    val terminalCallbacks = current.stage?.terminalWaiters?.toList().orEmpty()
                    val deferred = current.stage?.deferredCompletion
                    erase(current); operation = null
                    deferred?.invoke(failure(VaultFailureCode.CANCELLED))
                    stageCallbacks.forEach { it() }
                    terminalCallbacks.forEach { it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
                    callbacks.forEach { it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
                    scheduler.main { event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to current.id,
                        "phase" to if (fault) "error" else "revoked",
                        "result" to if (fault) mapOf("code" to "storage") else emptyMap<String, Any?>())) }
                }
            } }
        }
        val candidate = current.exactCandidateCleanup
        if (candidate != null) {
            abortCandidate(candidate) { aborted -> settled(aborted.isSuccess && !aborted.getOrDefault(true)) }
        } else {
            // The exact intake alias also resolves commit-before-adoption. Then
            // close a retained predecessor for lifecycle/terminal cancellation.
            drain({ if (scan != null) native.cancel(scan) else 0 }) { intakeClosed ->
                drain({ if (terminal != null) native.terminate(terminal) else 0 }) { terminalClosed ->
                    settled(intakeClosed && terminalClosed)
                }
            }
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

    private fun cancelStage(current: Operation, stage: Stage, completion: () -> Unit) {
        if (stage.commitStarted && stage.deferredPayload != null) {
            if (!current.terminating) current.exactCandidateCleanup = stage.candidate
            current.cleanup.add { completion() }
            terminateCurrent(current)
            return
        }
        stage.cancelWaiters.add(completion)
        watchCleanup(current)
        if (stage.phase == Phase.CLOSING) {
            finishStageCancellation(current, stage)
        } else stage.phase = Phase.CLOSING
        scheduler.main { synchronized(this) {
            if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING) return@synchronized
            endKeepAwake(current.id)
            clearCamera(stage.alias)
            // A queued/in-flight preparation may still publish its exact candidate.
            // Its completion re-enters cancellation; never race scan rollback against abort.
            if (stage.workerRunning || stage.intakeCleanupStarted) return@synchronized
            stage.intakeCleanupStarted = true
            fun settled(closed: Boolean) {
                synchronized(this) {
                    if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING) return@synchronized
                    if (!closed) { fault = true; terminateCurrent(current); return@synchronized }
                    stage.nativeClosed = true
                    finishStageCancellation(current, stage)
                }
            }
            val candidate = stage.candidate
            if (candidate != null) abortCandidate(candidate) { aborted ->
                settled(aborted.isSuccess && (aborted.getOrDefault(false) || current.response == null))
            } else drain({ native.cancel(stage.scan) }, ::settled)
        } }
    }

    private fun finishStageCancellation(current: Operation, stage: Stage) {
        if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING ||
            stage.workerRunning || stage.lateCleanup || !stage.nativeClosed) return
        val deferred = stage.deferredCompletion
        val terminalCallbacks = stage.terminalWaiters.toList()
        stage.terminalWaiters.clear()
        stage.erase(); current.stage = null; current.phase = Phase.IDLE
        // Every settled precommit abort has the same bounded association, even
        // when camera release or a refused preparation initiated its cleanup.
        current.abortedScan = current.response?.let {
            AbortedScan(current.id, stage.alias, it, current.capture, stage.ownerCurrent)
        }
        if (current.response == null) {
            erase(current); operation = null
        }
        stage.cancelWaiters.toList().forEach { it() }
        stage.cancelWaiters.clear()
        deferred?.invoke(failure(VaultFailureCode.CANCELLED))
        // A refused preparation cannot strand a terminal request queued behind it.
        terminalCallbacks.forEach {
            if (operation === current) terminate(current.id, it)
            else it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true))
        }
        settleCleanupWatchIfIdle(current)
    }

    protected fun responseReply(current: Operation): Map<String, Any?> {
        val response = current.response ?: fail(VaultFailureCode.CANCELLED)
        // Metadata alone can settle behind the cover. Frame reads still require foreground.
        if (!retained(current)) fail(VaultFailureCode.CANCELLED)
        val displayToken = response.pair.copyOfRange(0, 32)
        val acknowledgement = response.pair.copyOfRange(32, 64)
        val packet = try { native.redisplay(displayToken, acknowledgement) }
            finally { displayToken.fill(0); acknowledgement.fill(0) }
        try {
            if (packet.size !in 5..(ResponseLimits.maximumMetadataBytes + 4)) fail(VaultFailureCode.NATIVE)
            requireStatus(packet)
            val metadata = RoundResponseMetadata.parse(decodeObject(packet.copyOfRange(4, packet.size)),
                checkNotNull(current.nativeOperationId))
            if (metadata.requestDigest != response.requestDigest || metadata.aggregateReviewHash != response.reviewBinding ||
                metadata.itemCount != response.itemCount ||
                metadata.canonicalBytes != response.canonicalBytes || metadata.frameCount != response.frameCount ||
                response.metadata?.let { it != metadata } == true) fail(VaultFailureCode.NATIVE)
            response.metadata = metadata
            response.displayId = randomId()

            return mapOf("version" to 1, "id" to current.id, "phase" to "response", "displayId" to response.displayId,
                "frameCount" to metadata.frameCount, "coarserFrameCounts" to metadata.coarserFrameCounts,
                "repairFrameCount" to metadata.repairFrameCount)
        } finally { packet.fill(0) }
    }

    private fun publishStageEvent(current: Operation, stage: Stage, phase: String, result: Map<String, Any?>) {
        val capture = stage.capture
        val key = stage.captureBinding
        if (capture != null && key != null) {
            val mailbox = capture.selectedMailbox ?: fail(VaultFailureCode.STORAGE)
            val accepted = when (phase) {
                "scanProgress" -> mailbox.progress(key, stage.unique, stage.expected)
                "scanReady" -> mailbox.ready(key, stage.unique, stage.expected)
                "error", "revoked" -> mailbox.failureIfPending(key, phase, VaultFailureCode.entries.firstOrNull {
                    it.name.lowercase(java.util.Locale.ROOT) == result["code"]
                } ?: VaultFailureCode.NATIVE, result["nativeStatus"] as? Long)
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

    private fun drain(action: () -> Int, done: (Boolean) -> Unit) {
        val status = runCatching(action).getOrElse { done(false); return }
        if (status == VaultStatusCode.PENDING) scheduler.timeout(20) { drain(action, done) }
        else done(status in releasedStatuses)
    }

    /**
     * Arms the cleanup notice once per cleanup. A caller that joins after the
     * deadline is told again, so a late waiter sees the delayed state too.
     */
    protected fun watchCleanup(current: Operation) {
        val watch = current.cleanupWatch ?: SigningCleanupWatch(scheduler, this).also { current.cleanupWatch = it }
        if (watch.overdue) reportOverdue(current, watch)
        else watch.arm({ operation === current && cleanupPending(current) }) { reportOverdue(current, watch) }
    }
    private fun reportOverdue(current: Operation, watch: SigningCleanupWatch) {
        val id = current.id
        // Like the terminal event, deliver after the caller leaves; a settled
        // cleanup must not be followed by a stale delayed notice.
        scheduler.main { synchronized(this) {
            if (operation === current && current.cleanupWatch === watch && watch.overdue) {
                event(SigningCleanupWatch.delayedEvent(id))
            }
        } }
    }
    private fun cleanupPending(current: Operation) = current.terminating || current.phase == Phase.CLOSING ||
        current.frameDrain.isNotEmpty() || current.stage?.let { it.phase == Phase.CLOSING || it.cancelWaiters.isNotEmpty() || it.terminalWaiters.isNotEmpty() } == true
    protected fun settleCleanupWatchIfIdle(current: Operation) {
        if (operation !== current || !cleanupPending(current)) current.cleanupWatch?.settle()
    }
    protected fun live(current: Operation) = retained(current) && foreground()
    protected fun retained(current: Operation) =
        operation === current && ownerRetained(current.id, current.phase == Phase.CLOSING)
    private fun erase(current: Operation) {
        current.cleanupWatch?.settle()
        current.abortedScan = null
        current.handoff?.erase(); current.handoff = null
        current.exactCandidateCleanup?.fill(0); current.exactCandidateCleanup = null
        current.stage?.erase(); current.review?.erase(); current.response?.erase()
        current.terminal?.fill(0); current.lease?.fill(0)
    }
}
