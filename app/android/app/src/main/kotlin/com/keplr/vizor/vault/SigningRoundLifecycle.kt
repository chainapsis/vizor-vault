package com.keplr.vizor.vault

import java.lang.ref.WeakReference
import java.nio.ByteBuffer

/**
 * App-side owner of the one signing round, up to its delivered review. Rust owns
 * the phase, every close, rollback and wait. This object keeps the app-only
 * aliases, captures and decoded values, and runs what Rust returns.
 * A camera thread may read it or deliver a frame, so its state uses one monitor.
 */
internal sealed class SigningRoundLifecycle(
    scheduler: VaultScheduler,
    native: SigningRoundNative,
    /** Reports one round event to Rust on main. The reply may wait for a drain. */
    protected val request: (event: Int, arg: Long, reply: (Int) -> Unit) -> Unit,
    private val foreground: () -> Boolean,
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
    /** One scan. Its alias may still cancel a review that never reached Flutter, so it stays until the first approval. */
    protected class Scan(val id: String, val alias: String, val token: ByteArray, val replacementCandidate: Boolean) {
        var capture: ScanCaptureRecord? = null
        var unifiedCapture = false
        var unique = 0
        var expected = 0
        var finalProgress: Pair<Int, Int>? = null
        var ownerCurrent: () -> Boolean = { true }
        var closing = false
        var stoppedReported = false
        var prepared: PreparedReview? = null
        var completion: ((Result<Map<String, Any?>>) -> Unit)? = null
        var failure: Throwable? = null
        /** Preparation continues here after transient inactivity. */
        var resume: (() -> Unit)? = null
        fun erase() { prepared?.erase(); prepared = null; resume = null; token.fill(0) }
    }
    protected class Operation(var id: String) {
        var capture: ScanCaptureRecord? = null
        var captureAlias: String? = null
        var nativeOperationId: String? = null
        var scan: Scan? = null
        var review: Review? = null
        var response: Response? = null
        /** The last cancelled scan whose earlier response stayed. */
        var aborted: Scan? = null
        /** The whole round was asked to end, so its end is announced. */
        var ending = false
        /** A storage error was already reported for this operation's close. */
        var storageErrorReported = false
        var frameRunning = false
        val onClosed = mutableListOf<() -> Unit>()
        fun erase() { scan?.erase(); review?.erase(); response?.erase(); scan = null; review = null; response = null }
    }
    protected var operation: Operation? = null
        private set
    @Volatile private var fault = false
    protected final override fun latchCleanupFault() { fault = true }

    // Observe one coherent state without lending the mutable operation or any native tokens.
    class Observation(
        val id: String, val phase: Int, val scanPresent: Boolean, val frameRunning: Boolean,
        val reviewPresent: Boolean, val responsePresent: Boolean, val displayId: String?, val frameCount: Int?,
    )
    @Synchronized fun roundObservationForTest(): Observation? = operation?.let { current ->
        val response = current.response
        Observation(current.id, native.phase(), current.scan != null && current.review == null, current.frameRunning,
            current.review != null, response != null, response?.displayId, response?.metadata?.frameCount)
    }
    // Read through the observer's native entry point, outside the app's fault counters.
    @Synchronized fun roundReviewForTest(reader: SigningRoundNative): Map<String, Any?> {
        val review = checkNotNull(operation?.review)
        val handle = review.handle.copyOf()
        try {
            val packet = reader.review(handle)
            try {
                check(packet.size > 68)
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
        !fault && it.id == id && !it.ending && retained(it) && when (native.phase()) {
            RoundPhase.REVIEW -> it.review != null
            RoundPhase.RESPONSE -> it.response?.displayId != null
            else -> false
        }
    } == true
    val hasOwner get() = synchronized(this) { operation != null }
    val hasCleanupFault get() = fault
    fun ownsRound(id: String) = synchronized(this) { operation?.id == id }
    @Synchronized fun roundScanCleanupOwner(id: String, alias: String): String? =
        operation?.takeIf { it.scan?.id == id && it.scan?.alias == alias }?.id
    private fun scan(alias: String) = operation?.takeIf { it.review == null }?.scan?.takeIf { it.alias == alias }
    @Synchronized fun ownsUnifiedRound(id: String, alias: String) = operation?.id == id &&
        scan(alias)?.closing == false && native.phase() != RoundPhase.CLOSING
    @Synchronized fun ownsCamera(alias: String): Boolean = scan(alias) != null
    @Synchronized fun allowsCamera(alias: String): Boolean = scanning(alias) && live(operation!!)
    /** The final frame may land as transient inactivity begins; stopping its camera needs no foreground. */
    @Synchronized fun allowsTerminalResponse(alias: String): Boolean =
        scan(alias)?.closing == false && native.phase() == RoundPhase.STOPPING && retained(operation!!)
    private fun scanning(alias: String) = !fault && scan(alias)?.closing == false && native.phase() == RoundPhase.SCANNING
    protected fun live(current: Operation) = retained(current) && foreground()
    protected fun retained(current: Operation) = operation === current &&
        ownerRetained(current.id, current.ending || native.phase() == RoundPhase.CLOSING)

    // MARK: Scan

    @Synchronized fun startRound(id: String): Result<SharedSpendAdoption> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        val held = operation
        if (held != null && (held.id != id || held.scan != null || held.review != null || held.ending || held.frameRunning)) {
            fail(VaultFailureCode.BUSY)
        }
        val (token, replacementCandidate) = try { beginScan() } catch (error: Exception) {
            // A malformed reply may hide a scan that no alias names.
            if (fault) abandonScan()
            throw error
        }
        if (replacementCandidate != (held != null)) { token.fill(0); abandonScan(); fail(VaultFailureCode.NATIVE) }
        val current = held ?: Operation(id).also { operation = it }
        val alias = randomId()
        current.aborted = null
        current.response?.displayId = null
        current.scan = Scan(id, alias, token, replacementCandidate)
        if (!beginKeepAwake(id)) {
            close(current, LifecycleEvent.ROUND_CANCEL)
            fail(VaultFailureCode.BUSY)
        }
        SharedSpendAdoption(alias, replacementCandidate)
    }

    private fun abandonScan() = scheduler.main {
        request(LifecycleEvent.ROUND_CANCEL, 0) { if (it == LifecycleReply.STORAGE) fault = true }
    }

    @Synchronized fun attachCapture(id: String, alias: String, capture: ScanCaptureRecord): Boolean {
        val scan = scan(alias)?.takeIf { operation?.id == id && scanning(alias) } ?: return false
        if (scan.capture != null || capture.source.admission.handle != alias) return false
        adopt(scan, capture)
        return true
    }
    private fun adopt(scan: Scan, capture: ScanCaptureRecord) {
        scan.capture = capture
        operation?.capture = capture; operation?.captureAlias = scan.alias
    }

    @Synchronized fun adoptUnifiedRound(id: String, first: UnifiedRoundAdoption,
        capture: ScanCaptureRecord, activate: Boolean): Result<SharedSpendAdoption> = runCatching {
        scheduler.requireMain()
        if (operation != null || fault) { abandonScan(); fail(VaultFailureCode.STORAGE) }
        val alias = randomId()
        val current = Operation(id).also { operation = it }
        val scan = Scan(id, alias, first.scan.copyOf(), false).also { current.scan = it }
        scan.unifiedCapture = true; scan.unique = first.unique; scan.expected = first.expected
        adopt(scan, capture)
        // Partial stays on the same paused physical capture; no new reservation or view.
        val refusal = if (!activate || !foreground()) VaultFailureCode.CANCELLED
            else if (!first.ready && !beginKeepAwake(id)) VaultFailureCode.BUSY else null
        if (refusal != null) { close(current, LifecycleEvent.ROUND_CANCEL); fail(refusal) }
        SharedSpendAdoption(alias, false)
    }

    /** Reacquire scanning keep-awake or resume retained preparation after transient inactivity. */
    fun restoreKeepAwake() {
        val resume = synchronized(this) {
            val current = operation ?: return
            val scan = current.scan ?: return
            if (fault || !live(current)) return
            if (scanning(scan.alias)) beginKeepAwake(current.id)
            scan.resume.also { scan.resume = null }
        }
        resume?.invoke()
    }

    private fun scanProgress(
        current: Operation, scan: Scan, terminal: Boolean, unique: Int, expected: Int,
    ): SharedSpendScanProgress {
        // Rust already consumed this frame. Inactivity that began meanwhile
        // must not discard its result; the original ownership still applies.
        if (!retained(current)) fail(VaultFailureCode.CANCELLED)
        scan.unique = unique; scan.expected = expected
        if (terminal) scan.finalProgress = unique to expected
        else publishScanEvent(current, scan, "scanProgress", mapOf(
            "uniqueFragments" to unique, "expectedFragments" to expected,
        ))
        return SharedSpendScanProgress(terminal, unique, expected)
    }

    private fun frameResult(
        alias: String, eligible: (Scan) -> Boolean,
        deliver: (Scan, Operation) -> SharedSpendScanProgress,
    ): Result<SharedSpendScanProgress> = runCatching {
        val scan = scan(alias)?.takeIf(eligible) ?: fail(VaultFailureCode.CANCELLED)
        val current = checkNotNull(operation)
        // Transient inactivity closes frame intake without retiring the scan.
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        if (!live(current)) fail(VaultFailureCode.EXPIRED)
        deliver(scan, current)
    }.onFailure { error ->
        val failed = scan(alias)
        if ((error as? VaultFailure)?.code != VaultFailureCode.INACTIVE && failed?.closing == false) {
            publishScanError(failed, error)
            if (failed.unifiedCapture) {
                failed.capture?.close {}
                operation?.let { close(it, LifecycleEvent.ROUND_CANCEL) }
            }
        }
    }

    @Synchronized fun scanFrame(alias: String, fragment: ByteArray): Result<SharedSpendScanProgress> =
        frameResult(alias, { scanning(alias) }) { scan, current ->
            val packet = native.frame(scan.token, fragment)
            try {
                if (packet.size != 52) fail(VaultFailureCode.NATIVE)
                val value = ByteBuffer.wrap(packet)
                val status = value.int
                if (status !in roundProgressStatuses) throw statusFailure(status)
                val matches = scan.token.indices.all { packet[it + 4] == scan.token[it] }
                value.position(36)
                val unique = value.int; val expected = value.int
                val state = value.int
                val frameReply = value.int
                if (frameReply == CameraFrame.PAUSED || frameReply == CameraFrame.IGNORED) {
                    throw VaultFailure(VaultFailureCode.INACTIVE)
                }
                if (frameReply != CameraFrame.PROGRESS && frameReply != CameraFrame.TERMINAL) fail(VaultFailureCode.NATIVE)
                if (!matches || (state == 3) != (status == 0)) fail(VaultFailureCode.NATIVE)
                scanProgress(current, scan, state == 3, unique, expected)
            } finally { packet.fill(0) }
        }

    @Synchronized fun cameraFrameResult(alias: String, result: CameraFrameResult): Result<SharedSpendScanProgress> =
        frameResult(alias, { !fault && !it.closing && native.phase() != RoundPhase.CLOSING }) { scan, current ->
            when (result.outcome) {
                CameraFrame.PAUSED, CameraFrame.IGNORED -> throw VaultFailure(VaultFailureCode.INACTIVE)
                CameraFrame.PROGRESS, CameraFrame.TERMINAL -> scanProgress(
                    current, scan, result.outcome == CameraFrame.TERMINAL,
                    result.uniqueFragments, result.expectedFragments,
                )
                CameraFrame.ERROR -> throw statusFailure(result.errorStatus)
                CameraFrame.FATAL -> throw VaultFailure(when (result.error) {
                    CameraFrameError.RESOURCE_LIMIT -> VaultFailureCode.RESOURCE_LIMIT
                    else -> VaultFailureCode.NATIVE
                })
                else -> fail(VaultFailureCode.NATIVE)
            }
        }

    @Synchronized fun readyProgress(id: String, handle: String): Pair<Int, Int>? =
        if (operation?.id == id) scan(handle)?.finalProgress else null

    @Synchronized fun cameraStopped(alias: String): Boolean {
        val scan = scan(alias)?.takeIf { !it.closing && !it.stoppedReported &&
            native.phase() == RoundPhase.STOPPED } ?: return false
        val current = checkNotNull(operation)
        return runCatching {
            scheduler.requireMain()
            if (!scan.stoppedReported) {
                scan.stoppedReported = true
                publishScanEvent(current, scan, "scanReady", mapOf("handle" to alias))
            }
        }.onFailure { publishScanError(scan, it); close(current, LifecycleEvent.ROUND_CANCEL) }.isSuccess
    }

    @Synchronized fun cameraStoppedAfterEvent64(alias: String): Boolean = cameraStopped(alias)

    // MARK: Review

    fun acknowledgeRoundHidden(id: String, alias: String, ownerCurrent: () -> Boolean = { true },
        completion: (Result<Map<String, Any?>>) -> Unit) = synchronized(this) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id }
        val scan = scan(alias)?.takeIf { !it.closing && it.completion == null && native.phase() == RoundPhase.STOPPED }
        if (current == null || scan == null || !retained(current)) return@synchronized completion(failure(VaultFailureCode.CANCELLED))
        if (scan.capture?.closedAndDrained == false) return@synchronized completion(failure(VaultFailureCode.STORAGE))
        endKeepAwake(id)
        scan.ownerCurrent = ownerCurrent
        scan.completion = completion
        val previousNativeId = current.nativeOperationId
        val token = scan.token.copyOf()
        work(current, scan, {
            try { prepareReview(id, previousNativeId, token, scan.replacementCandidate) } finally { token.fill(0) }
        }, PreparedReview::erase) { ready ->
            scan.prepared = ready
            if (ready.review == null) deliver(current, scan) {
                if (current.response?.pair?.contentEquals(ready.pair) != true) fail(VaultFailureCode.NATIVE)
                responseReply(current) + mapOf("outcome" to "replay", "ownerId" to current.id)
            } else commit(current, scan, ready)
        }
    }

    private fun commit(current: Operation, scan: Scan, ready: PreparedReview) {
        work(current, scan, { foreground().also { if (it) commitReview(ready) } }, { ready.erase() }) { committed ->
            if (!committed) commit(current, scan, ready)
            else deliver(current, scan) {
                // Every alias, review field and reply allocation already exists.
                current.nativeOperationId = ready.nativeId
                current.id = checkNotNull(ready.ownerId)
                current.response?.erase(); current.response = null
                current.review = ready.review
                scan.prepared = null
                ready.candidate.fill(0)
                ready.reply
            }
        }
    }

    /** Runs one worker step of a preparation, then continues in the foreground while its scan is still wanted. */
    private fun <T : Any> work(current: Operation, scan: Scan, body: () -> T, drop: (T) -> Unit, next: (T) -> Unit) {
        scheduler.worker {
            val result = runCatching(body)
            scheduler.main { settled(current, scan, result, drop, next) }
        }
    }
    private fun <T : Any> settled(current: Operation, scan: Scan, result: Result<T>, drop: (T) -> Unit, next: (T) -> Unit) {
        // Admission and ownership checks must happen outside the owner monitor.
        val admission = runCatching {
            if (result.isSuccess && foreground()) preparationAdmission()
            if (!scan.ownerCurrent()) fail(VaultFailureCode.CANCELLED)
        }
        synchronized(this) {
            // A close that overtook this step answers the caller itself.
            val wanted = operation === current && current.scan === scan && !scan.closing && !current.ending
            val refusal = admission.exceptionOrNull() ?: if (retained(current)) null else VaultFailure(VaultFailureCode.CANCELLED)
            val error = result.exceptionOrNull() ?: refusal
            if (wanted && error == null && !foreground()) {
                scan.resume = { settled(current, scan, result, drop, next) }
            } else if (wanted && error == null) next(result.getOrThrow())
            else {
                result.getOrNull()?.let(drop)
                if (wanted) {
                    scan.failure = error
                    close(current, if (refusal != null) LifecycleEvent.ROUND_END else LifecycleEvent.ROUND_CANCEL)
                }
            }
        }
    }

    private fun deliver(current: Operation, scan: Scan, reply: () -> Map<String, Any?>) {
        val value = runCatching(reply).getOrElse {
            scan.failure = it
            return close(current, LifecycleEvent.ROUND_CANCEL)
        }
        val completion = scan.completion
        scan.completion = null
        if (current.review == null) { scan.erase(); current.scan = null }
        try { completion?.invoke(Result.success(value)) } catch (error: Throwable) {
            close(current, LifecycleEvent.ROUND_END)
            if (error !is Exception) throw error
        }
    }

    // MARK: Close

    /**
     * Fences what the close makes unusable, then asks Rust for it and settles the answer.
     * The request runs on main after the caller left the monitor.
     */
    protected fun close(current: Operation, requested: Int, announce: Boolean = true, done: (Int) -> Unit = {}) {
        val scan = current.scan
        val event = if (fault) LifecycleEvent.ROUND_END else requested
        scan?.closing = true; scan?.resume = null
        if (event == LifecycleEvent.ROUND_END) {
            current.aborted = null; current.response?.displayId = null
        }
        // A delivered review ends with its scan.
        current.ending = current.ending || announce && (event == LifecycleEvent.ROUND_END || current.review != null)
        scheduler.main {
            if (synchronized(this) { operation !== current || event == LifecycleEvent.ROUND_CANCEL && current.scan !== scan }) {
                done(LifecycleReply.ROUND_ABSENT)
            } else {
                endKeepAwake(current.id)
                request(event, 0) { reply -> synchronized(this) { settle(current, reply, event) }; done(reply) }
            }
        }
    }

    private fun settle(current: Operation, reply: Int, event: Int) {
        if (reply == LifecycleReply.STORAGE) fault = true
        if (operation !== current) return
        val scan = current.scan
        val completion = scan?.completion
        scan?.completion = null
        // RUST owns keep/drop: ROUND_RETAINED keeps the predecessor response;
        // ROUND_ABSENT on a scan-cancel means no close ran and the response is still live.
        val keepsResponse = reply == LifecycleReply.ROUND_RETAINED ||
            reply == LifecycleReply.ROUND_ABSENT && event == LifecycleEvent.ROUND_CANCEL && current.response != null
        if (keepsResponse && !fault) {
            if (scan != null) { scan.erase(); current.aborted = scan; current.scan = null }
        } else {
            current.erase()
            operation = null
            val id = current.id
            if (current.ending) {
                if (fault) {
                    if (!current.storageErrorReported) {
                        current.storageErrorReported = true
                        scheduler.main { event(envelope(id, "error", mapOf("code" to "storage"))) }
                    }
                } else {
                    scheduler.main { event(envelope(id, "revoked", emptyMap())) }
                }
            }
        }
        completion?.invoke(if (fault) failure(VaultFailureCode.STORAGE)
            else Result.failure(scan?.failure ?: VaultFailure(VaultFailureCode.CANCELLED)))
        current.onClosed.toList().forEach { it() }
        current.onClosed.clear()
    }

    private fun keeps(current: Operation?, id: String, alias: String, ownerCurrent: () -> Boolean): Boolean {
        val aborted = current?.aborted ?: return false
        if (!aborted.ownerCurrent()) { current.aborted = null; return false }
        if (fault || operation !== current || current.id != id || current.scan != null || aborted.id != id ||
            aborted.alias != alias || native.phase() != RoundPhase.RESPONSE) return false
        // A storage owner that changed once can never claim the response again.
        return ownerCurrent().also { if (!it) current.aborted = null }
    }

    /** A successful native receipt may wait for capture cleanup before channel delivery. */
    @Synchronized fun reconcileRoundScanCancellation(id: String, alias: String, outcome: SigningScanCancelOutcome,
        ownerCurrent: () -> Boolean): Result<SigningScanCancelOutcome> =
        if (fault) failure(VaultFailureCode.STORAGE)
        else Result.success(outcome.copy(retained = outcome.retained && keeps(operation, id, alias, ownerCurrent)))

    /** [capture] also names the review or close its scan became. */
    @Synchronized fun cancelRoundScan(id: String, alias: String, capture: ScanCaptureRecord? = null,
        ownerCurrent: () -> Boolean = { true }, completion: (Result<SigningScanCancelOutcome>) -> Unit) {
        if (fault) return completion(failure(VaultFailureCode.STORAGE))
        val current = operation
        val scan = current?.scan?.takeIf { it.id == id && it.alias == alias && (capture == null || current.capture === capture) }
        val captured = capture != null && current?.id == id && current.capture === capture && current.captureAlias == alias &&
            (current.review != null || native.phase() == RoundPhase.CLOSING)
        if (current == null || scan == null && !captured) return completion(Result.success(
            SigningScanCancelOutcome(SigningScanCancelStatus.ABSENT, keeps(current, id, alias, ownerCurrent))))
        scan?.ownerCurrent = ownerCurrent
        close(current, LifecycleEvent.ROUND_CANCEL) { reply -> synchronized(this) {
            if (reply != LifecycleReply.STORAGE && operation === current && !ownerCurrent()) {
                // The earlier response outlived its storage owner.
                close(current, LifecycleEvent.ROUND_END) { completion(failure(VaultFailureCode.STORAGE)) }
            } else completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(
                SigningScanCancelOutcome(SigningScanCancelStatus.REVOKED, keeps(current, id, alias, ownerCurrent))))
        } }
    }
    @Synchronized fun cancelHandle(alias: String): Boolean {
        scan(alias) ?: return false
        close(checkNotNull(operation), LifecycleEvent.ROUND_CANCEL)
        return true
    }
    @Synchronized fun cancelRoundReview(id: String, reviewId: String, completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id && it.review?.id == reviewId } ?: return completion(Result.success(false))
        // The caller learns the end from this answer alone.
        close(current, LifecycleEvent.ROUND_END, announce = false) {
            completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(false))
        }
    }
    @Synchronized fun terminateRound(id: String, completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id }
            ?: return completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(false))
        close(current, LifecycleEvent.ROUND_END) { completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
    }
    @Synchronized fun interrupt() { operation?.let { close(it, LifecycleEvent.ROUND_END) } }

    /** Rust says the running close or hide is late. It is never a cleanup result. */
    @Synchronized fun reportDelayedCleanup() { operation?.let { event(envelope(it.id, "cleanupDelayed", emptyMap())) } }

    protected abstract fun responseReply(current: Operation): Map<String, Any?>

    // MARK: Scan events

    protected fun envelope(id: String, phase: String, result: Map<String, Any?>): Map<String, Any?> =
        mapOf("version" to 1, "kind" to "sharedSpend", "id" to id, "phase" to phase, "result" to result)
    private fun publishScanError(scan: Scan, error: Throwable) {
        val result = ((error as? VaultFailure) ?: VaultFailure(VaultFailureCode.NATIVE)).signingErrorResult()
        val delivered = publishScanEvent(checkNotNull(operation), scan, "error", result)
        if (delivered && result["code"] == "storage") operation?.storageErrorReported = true
    }

    /** Returns whether this event was queued for main delivery. */
    private fun publishScanEvent(current: Operation, scan: Scan, phase: String, result: Map<String, Any?>): Boolean {
        val capture = scan.capture
        val recipient = WeakReference(this)
        val original = WeakReference(scan)
        val value = envelope(current.id, phase, result)
        // A terminal refusal must reach the Rust mailbox even when the source
        // capture closes before the queued main-thread delivery runs.
        val debt = if (phase == "error") null else capture?.admit(ScanCaptureDebt.MAIN, capture.consumerEpoch)
        scheduler.main {
            try {
                val adapter = if (debt == null) recipient.get() else debt.promoteActor(recipient)
                adapter?.deliverScanEvent(original, value)
            } catch (_: Throwable) { debt?.failCapture() }
            finally { debt?.close() }
        }
        return true
    }
    @Synchronized private fun deliverScanEvent(original: WeakReference<Scan>, value: Map<String, Any?>) {
        val scan = original.get() ?: return
        if (operation?.scan === scan && (!scan.closing || value["phase"] == "error")) event(value)
    }
}
