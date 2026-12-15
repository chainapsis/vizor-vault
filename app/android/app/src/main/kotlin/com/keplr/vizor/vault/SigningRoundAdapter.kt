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
    fun prepareHidden(hidden: ByteArray): ByteArray?
    fun preparedReview(candidate: ByteArray): ByteArray?
    fun commitPrepared(candidate: ByteArray, binding: ByteArray): ByteArray?
    fun preparedState(candidate: ByteArray): ByteArray?
    fun abortPrepared(candidate: ByteArray): ByteArray?
    fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray): ByteArray
    fun rollback(lease: ByteArray): ByteArray
    fun redisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray
    fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray
    fun selectedNetwork(): Int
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
    override fun prepareHidden(hidden: ByteArray) = NativeBridge.roundPrepareHidden(hidden)
    override fun preparedReview(candidate: ByteArray) = NativeBridge.roundPreparedReview(candidate)
    override fun commitPrepared(candidate: ByteArray, binding: ByteArray) =
        AndroidSessionSelection.process.admit(
            { NativeBridge.roundCommitPrepared(candidate, binding) },
            { it?.fill(0) },
        )
    override fun preparedState(candidate: ByteArray) = NativeBridge.roundPreparedState(candidate)
    override fun abortPrepared(candidate: ByteArray) = NativeBridge.roundAbortPrepared(candidate)
    override fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray) = NativeBridge.roundApproveObserved(review, binding, terminal)
    override fun rollback(lease: ByteArray) = NativeBridge.roundRollback(lease)
    override fun redisplay(display: ByteArray, acknowledgement: ByteArray) = NativeBridge.roundRedisplay(display, acknowledgement)
    override fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int) = NativeBridge.roundResponseFrame(display, acknowledgement, index)
    override fun selectedNetwork() = NativeBridge.signerNetwork()
    override fun cancel(scan: ByteArray) = NativeBridge.roundCancelIntake(scan)
    override fun conceal(request: ByteArray) = NativeBridge.roundConcealRequest(request)
    override fun terminate(terminal: ByteArray) = NativeBridge.roundTerminalCancel(terminal)
}

/** This numeric group controls refusal rollback and the post-admission event. */
internal val vaultRequestRefusalStatuses = setOf(1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33)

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
    private val preparationAdmission: () -> Unit = {},
) {
    private enum class Phase { SCANNING, STOPPING, STOPPED, PREPARING, REVIEW, AUTH, IDLE, CLOSING }
    private class Stage(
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
    private class Review(
        val id: String, val handle: ByteArray, val retire: ByteArray,
        val binding: ByteArray, val requestDigest: String,
        val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        fun erase() { handle.fill(0); retire.fill(0); binding.fill(0) }
    }
    private class Response(
        val pair: ByteArray, val requestDigest: String, val reviewBinding: String,
        val itemCount: Int, val canonicalBytes: Int, val frameCount: Int,
    ) {
        var displayId: String? = null
        var metadata: RoundResponseMetadata? = null
        fun erase() { pair.fill(0); displayId = null; metadata = null }
    }
    private class CommittedHandoff(
        val originalId: String, val alias: String, val candidate: ByteArray,
        val scan: ByteArray,
    ) {
        fun erase() { candidate.fill(0); scan.fill(0) }
    }
    private class AbortedScan(
        val id: String, val alias: String, val response: Response,
        val capture: ScanCaptureRecord?, val ownerCurrent: () -> Boolean,
    )
    private class PreparedReview(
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
    private class Operation(var id: String) {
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
    }
    private var operation: Operation? = null
    @Volatile private var fault = false
    val hasOwner get() = synchronized(this) { operation != null }
    val hasCleanupFault get() = synchronized(this) { fault }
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
            requirePacket(packet, 48)
            val value = ByteBuffer.wrap(packet)
            value.int
            val token = ByteArray(32).also(value::get).also(::requireToken)
            if (value.int != 0 || value.int != 0) fail(VaultFailureCode.NATIVE)
            val beginState = value.int
            if (beginState !in setOf(0, 4)) fail(VaultFailureCode.NATIVE)
            token to (beginState == 4)
        } catch (error: Exception) {
            if (current.terminal == null && current.response == null) operation = null
            throw error
        } finally { packet.fill(0) }
        if (replacementCandidate && current.response == null) {
            val released = runCatching { native.cancel(scan) in setOf(0, 2, 5) }.getOrDefault(false)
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
            if (status !in setOf(0, 4)) throw statusFailure(status)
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
        if (!live(current)) return completion(failure(VaultFailureCode.EXPIRED))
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

    private fun prepareReview(id: String, previousNativeId: String?, stage: Stage): PreparedReview {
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
                requireCanonicalPacket(packet, 204)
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
                if (snapshotStatus != 0 && (snapshotStatus != 33 || snapshot.size != 68 ||
                    (4 until snapshot.size).any { snapshot[it] != 0.toByte() })) fail(VaultFailureCode.NATIVE)
                requireStatus(snapshot)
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

    private fun commitReview(prepared: PreparedReview) {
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
        requireCanonicalPacket(packet, 104)
        if (ByteBuffer.wrap(packet, 4, 4).int != 2) fail(VaultFailureCode.NATIVE)
        requireTokenAt(packet, 8)
        val review = checkNotNull(prepared.review)
        if (!(0 until 32).all { packet[it + 40] == review.retire[it] } ||
            !(0 until 32).all { packet[it + 72] == prepared.terminal[it] }) fail(VaultFailureCode.NATIVE)
        packet.copyInto(review.handle, 0, 8, 40)
    }

    private fun requireCanonicalPacket(packet: ByteArray, size: Int) {
        if (packet.size != size) fail(VaultFailureCode.NATIVE)
        val status = ByteBuffer.wrap(packet).int
        if (status != 0 && (4 until packet.size).any { packet[it] != 0.toByte() }) fail(VaultFailureCode.NATIVE)
        requireStatus(packet)
    }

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
                    if (status == 4) null else {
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
        protected.finishRound(id, lease, review.retire, current.terminal!!, actionDeadline) { result ->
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
                    // After admission the credential reply is closed, so a request refusal's
                    // cause reaches Flutter only as this coded event, as on iOS. Other failures
                    // keep the revoked close and the credential reply.
                    val failure = replied.exceptionOrNull() as? VaultFailure
                    val requestRefusal = failure?.nativeStatus?.toInt()?.let { it in vaultRequestRefusalStatuses }
                        ?: (failure?.code in localRequestRefusals)
                    if (requestRefusal) scheduler.main {
                        event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to current.id, "phase" to "error",
                            "result" to checkNotNull(failure).signingErrorResult()))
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

    private fun afterFrame(current: Operation, done: () -> Unit) {
        if (current.frameRunning) current.frameDrain.add(done) else done()
    }

    @Synchronized fun displayId(id: String): String? = operation?.takeIf { it.id == id }?.response?.displayId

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
        drain({ native.conceal(review.retire) }) { cleanup ->
            protected.cancel { protectedCleanup ->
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
            awaitStageWorker(current) { protected.cancel { protectedClosed ->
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
    }

    private fun responseReply(current: Operation): Map<String, Any?> {
        val response = current.response ?: fail(VaultFailureCode.CANCELLED)
        if (!live(current)) fail(VaultFailureCode.EXPIRED)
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
        if (status == 4) scheduler.timeout(20) { drain(action, done) }
        else done(status in setOf(0, 2, 5))
    }
    private fun live(current: Operation) = retained(current) && foreground()
    private fun retained(current: Operation) = operation === current && current.phase != Phase.CLOSING
    private fun erase(current: Operation) {
        current.abortedScan = null
        current.handoff?.erase(); current.handoff = null
        current.exactCandidateCleanup?.fill(0); current.exactCandidateCleanup = null
        current.stage?.erase(); current.review?.erase(); current.response?.erase()
        current.terminal?.fill(0); current.lease?.fill(0)
    }
    private fun requirePacket(packet: ByteArray, size: Int) { if (packet.size != size) fail(VaultFailureCode.NATIVE); requireStatus(packet) }
    private fun requireStatus(packet: ByteArray) { if (packet.size < 4) fail(VaultFailureCode.NATIVE); val status = ByteBuffer.wrap(packet).int; if (status != 0) throw statusFailure(status) }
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
    private fun statusFailure(status: Int): VaultFailure = when (status) {
        9 -> { fault = true; VaultFailure(VaultFailureCode.STORAGE) }
        4 -> VaultFailure(VaultFailureCode.BUSY)
        5 -> VaultFailure(VaultFailureCode.EXPIRED)
        else -> if (status in vaultRequestRefusalStatuses) nativeStatusFailure(status)
            else VaultFailure(VaultFailureCode.NATIVE)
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

internal fun validSigningRoundReview(
    root: Map<String, Any?>,
    expectedBinding: String,
    selectedNetwork: () -> String = { VaultNetwork.selected().label },
): Boolean {
    val money = ResponseLimits.maximumMoney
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
    val fields = setOf("schema_version", "profile", "purpose", "operation_id", "request_digest", "network", "account_commitment",
        "member_count", "review_binding", "projected_response_geometry", "content")
    if (root.keys != fields || uint(root["schema_version"]) != 1L || root["profile"] != "signing_request" || root["review_binding"] != expectedBinding ||
        listOf("operation_id", "request_digest", "account_commitment", "review_binding").any { !digest(root[it]) }) return false
    val network = root["network"]
    if (network !in setOf("mainnet", "testnet") || network != selectedNetwork()) return false
    val count = uint(root["member_count"], ResponseLimits.maximumMembers.toLong()) ?: return false
    if (count == 0L) return false
    val geometry = obj(root["projected_response_geometry"]) ?: return false
    // Unclassified metadata has wider structural limits. The captured review already knows its purpose.
    val (maxBytes, maxFrames) = when (root["purpose"]) {
        "payment", "voting_delegation" -> ResponseLimits.ordinaryResponseBytes.toLong() to ResponseLimits.ordinaryResponseFrames.toLong()
        "pq_transparent" -> ResponseLimits.pqResponseBytes.toLong() to ResponseLimits.pqResponseFrames.toLong()
        else -> return false
    }
    if (geometry.keys != setOf("canonical_bytes", "fragment_count", "max_qr_side", "qr_payload_bytes") ||
        uint(geometry["canonical_bytes"], maxBytes) !in 1L..maxBytes ||
        uint(geometry["fragment_count"], maxFrames) !in 1L..maxFrames ||
        geometry["max_qr_side"] != null || geometry["qr_payload_bytes"] != null) return false
    val content = obj(root["content"]) ?: return false
    if (root["purpose"] == "pq_transparent") {
        return count == 1L && content["network"] == network && content["account_commitment"] == root["account_commitment"] && content.keys == setOf(
            "network", "account_commitment", "expiry_height", "input_kind", "input_zat",
            "action", "headline_zat", "recipient_count", "fee_zat", "fee_above_standard",
            "change_index_unusual", "total_leaving_zat", "kept_zat", "outputs",
        )
    }
    val members = objects(content["members"], ResponseLimits.maximumMembers) ?: return false
    if (members.size.toLong() != count) return false
    val memberFields = if (root["purpose"] == "payment") setOf("ordinal", "review", "change_index_unusual")
        else setOf("ordinal", "review")
    if (members.withIndex().any { (index, member) ->
        val review = obj(member["review"])
        member.keys != memberFields || uint(member["ordinal"], 0xffff_ffffL) != index.toLong() || review == null ||
            review["network"] != network || review["account_commitment"] != root["account_commitment"]
    }) return false
    when (root["purpose"]) {
        "payment" -> {
            if (members.any { member ->
                val review = obj(member["review"]) ?: return false
                val inputs = objects(review["inputs"], ResponseLimits.maximumTotalActions) ?: return false
                inputs.any { !validateShieldedInputAddressSource(it) }
            }) return false
            if (content.keys != setOf("fee_zat", "fee_above_standard", "change_index_unusual", "total_leaving_zat", "pools", "verified_intermediates", "members")) return false
            val intermediates = objects(content["verified_intermediates"], ResponseLimits.maximumIntermediates) ?: return false
            return intermediates.all { it.keys == setOf("parent_ordinal", "pool", "action_index", "value_zat") &&
                uint(it["parent_ordinal"], 0xffff_ffffL) != null && uint(it["action_index"], 0xffff_ffffL) != null && uint(it["value_zat"]) != null && it["pool"] in setOf("transparent", "sapling", "orchard", "ironwood") }
        }
        "voting_delegation" -> {
            if (content.keys != setOf("round_id", "round_name", "snapshot_height", "hotkey_address", "hotkey_receiver", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "members") || !digest(content["round_id"]) || !digest(content["hotkey_receiver"], 43)) return false
            val title = content["round_name"] as? String ?: return false
            if (title.toByteArray(Charsets.UTF_8).size !in 1..ResponseLimits.maximumRoundNameBytes || title.any { c ->
                c in charArrayOf('\u0000', '\n', '\u000b', '\u000c', '\r', '\u0085', '\u061c', '\u200e', '\u200f', '\u2028', '\u2029') || c in '\u202a'..'\u202e' || c in '\u2066'..'\u2069'
            }) return false
            val snapshot = uint(content["snapshot_height"], 0xffff_ffffL) ?: return false
            val address = content["hotkey_address"] as? String ?: return false
            if (address.isEmpty() || address.toByteArray(Charsets.UTF_8).size > ResponseLimits.maximumRoundAddressBytes) return false
            val raw = uint(content["raw_amount_zat"]) ?: return false
            val delegated = uint(content["delegated_amount_zat"]) ?: return false
            val ballots = uint(content["ballot_count"], ResponseLimits.maximumBallots.toLong()) ?: return false
            if (ballots == 0L || delegated != ballots * ResponseLimits.votingUnitZat) return false
            val memberFields = setOf("schema_version", "request_id", "request_digest", "review_hash", "network", "account_commitment", "consensus_branch_id", "round_id", "round_name", "snapshot_height", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "hotkey_address", "hotkey_receiver", "effect_hash", "shielded_sighash", "context_digest", "required_signatures")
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
                val memberBallots = uint(member["ballot_count"], ResponseLimits.maximumBallots.toLong()) ?: return false
                if (memberBallots == 0L || memberRaw / ResponseLimits.votingUnitZat != memberBallots || memberDelegated != memberBallots * ResponseLimits.votingUnitZat) return false
                val signatures = objects(member["required_signatures"], 1) ?: return false
                if (signatures.size != 1 || signatures[0].keys != setOf("pool", "action_index") || signatures[0]["pool"] != "ironwood" || uint(signatures[0]["action_index"]) != 0L) return false
                if (rawSum > money - memberRaw || delegatedSum > money - memberDelegated || ballotSum > ResponseLimits.maximumBallots.toLong() - memberBallots) return false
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
