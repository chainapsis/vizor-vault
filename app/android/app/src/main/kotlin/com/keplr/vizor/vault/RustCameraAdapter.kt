package com.keplr.vizor.vault

import android.content.Context
import android.os.Handler
import android.os.Looper

internal enum class CameraPurpose(val rust: Int) {
    RECEIVE_ADDRESS(1),
    UNIFIED(2),
    REQUEST_REVIEW(3);

    companion object {
        fun fromRust(value: Int): CameraPurpose? = entries.firstOrNull { it.rust == value }
    }
}

internal data class RustCameraLease(
    val cameraId: Long,
    val viewId: Int,
    var handle: String,
    val ownerTicket: Long,
    var consumerEpoch: Long,
    var purpose: CameraPurpose,
)

/** Native relay of the Rust/flow presentation identity for one camera id. */
internal data class CameraPresentation(
    val cameraId: Long,
    val viewId: Int,
    val handle: String,
    val consumerEpoch: Long,
    val purpose: CameraPurpose,
)

internal data class CameraSnapshot(
    val ticket: Long,
    val consumerEpoch: Long,
    val phase: Int,
    val purpose: Int,
    val actions: Int,
    val refusal: Int,
    val revision: Int,
    val fault: Int,
) {
    companion object {
        val EMPTY = CameraSnapshot(0, 0, CameraPhase.NONE, 0, 0, 0, 0, CameraFault.NONE)
        fun decode(packet: ByteArray?): CameraSnapshot? = CameraSnapshotPacket.decode(packet)?.let {
            CameraSnapshot(it.ticket, it.consumerEpoch, it.phase, it.purpose, it.actions, it.refusal, it.revision, it.fault)
        }
    }
}

internal interface RustCameraHost {
    /** Runs one ordered snapshot action and calls [completion] once it is done. */
    fun executeCameraAction(action: Int, snapshot: CameraSnapshot, completion: () -> Unit)
    /** Stops hardware and drains admitted app work; true only on proven physical close. */
    fun closeCameraPhysically(completion: (Boolean) -> Unit)
    /** Executes the real host release after closed and hidden were reported. */
    fun releaseCameraHost(): Boolean
    /** Opens frame ingress after Rust entered ACTIVE. */
    fun openIngress(cameraId: Long) {}
    /** Re-asks for START after Rust refused an inactive start and ACTIVE returned. */
    fun restartStart(cameraId: Long) {}
    /** Relays a non-zero Rust camera refusal (for example the 10 s start expiry). */
    fun cameraRefused(cameraId: Long, refusal: Int) {}
    /** Runs after CAMERA_CAPTURE_CLOSED or its cleanup failure was reported. */
    fun captureClosedReported(ok: Boolean) {}
}

/**
 * Process-lived Rust camera adapter. It owns the one Rust camera id, reads and
 * executes the Rust snapshot actions in order, sends one CAMERA_EFFECTS_DONE
 * acknowledgement per snapshot revision after every action of that snapshot is
 * done, routes CAMERA_CHANGED/CAMERA_CLOSE from any lifecycle host, and keeps
 * the physical view strongly until Rust reports RELEASED or the slot clears.
 * Oscillating process state stays here.
 */
internal object RustCameraAdapter {
    private class ActionBatch(val cameraId: Long, val revision: Int, var remaining: Int)
    private val main by lazy { Handler(Looper.getMainLooper()) }
    private val order = intArrayOf(
        CameraAction.RUN, CameraAction.PAUSE, CameraAction.RESUME, CameraAction.FENCE,
        CameraAction.REBIND, CameraAction.FIRST_FRAME, CameraAction.TORCH, CameraAction.RELEASE_HOST,
    )
    private var deliverResult: ((LifecycleResult) -> Unit)? = null
    private var lease: RustCameraLease? = null
    private var host: RustCameraHost? = null
    private var snapshot: CameraSnapshot = CameraSnapshot.EMPTY
    private var closing = false
    private val closeWaiters = mutableListOf<(Boolean) -> Unit>()
    private var syncing = false
    private var syncAgain = false
    private var actionBatch: ActionBatch? = null
    private var hiddenReportedFor: Long = 0
    private var applyingCloseFailure = false
    private var closeRetryScheduled = false
    private var closeRetryAttempt = 0
    private var closeRetryToken = 0L
    private var closeFailureReportedFor = 0L
    private var debugCloseFailureReports = 0
    private var debugCloseAttempts = 0
    private var debugFirstCloseAttemptMs = 0L
    private var debugSecondCloseAttemptMs = 0L
    private var closeReceiptFor = 0L
    private var ingressOpenFor = 0L
    private var refusalNotified: Pair<Long, Int>? = null
    private var presentation: CameraPresentation? = null

    fun initialize(context: Context, deliver: (LifecycleResult) -> Unit) {
        deliverResult = deliver
        if (lease != null && snapshot.ticket != lease?.cameraId) sync()
    }

    val activeLease: RustCameraLease? get() = lease
    val activeHost: RustCameraHost? get() = host
    val hasCamera: Boolean get() = lease != null
    fun currentSnapshot(): CameraSnapshot = snapshot

    // The physical host may already be detached while Rust still owns teardown.
    private fun privacySnapshot(): CameraSnapshot? =
        if (lease == null) snapshot else CameraSnapshot.decode(NativeBridge.cameraSnapshot(0))

    val hasCleanupFault: Boolean get() {
        val current = privacySnapshot() ?: return true
        return current.fault == CameraFault.CLEANUP ||
            current.phase == CameraPhase.CLEANUP_FAULT || current.phase == CameraPhase.HANDOFF_FAULT
    }

    val requiresPrivacyCover: Boolean get() = when (privacySnapshot()?.phase) {
        null, CameraPhase.CLOSING, CameraPhase.CLOSED, CameraPhase.RELEASING,
        CameraPhase.CLEANUP_FAULT, CameraPhase.HANDOFF_FAULT -> true
        else -> false
    }
    internal val closeAttemptCount: Int get() = if (BuildConfig.DEBUG) debugCloseAttempts else 0
    internal val closeFailureReportCount: Int get() = if (BuildConfig.DEBUG) debugCloseFailureReports else 0
    internal val firstCloseRetryGapMs: Long
        get() = if (BuildConfig.DEBUG && debugCloseAttempts >= 2) {
            debugSecondCloseAttemptMs - debugFirstCloseAttemptMs
        } else -1L

    fun leaseFor(cameraId: Long): RustCameraLease? = lease?.takeIf { it.cameraId == cameraId }
    fun presentation(cameraId: Long): CameraPresentation? =
        presentation?.takeIf { it.cameraId == cameraId }

    /** Relays Rust's selected consumer handle/epoch to the host without owning it. */
    fun selectConsumer(cameraId: Long, handle: String, epoch: Long) {
        if (!onMainNow()) { main.post { selectConsumer(cameraId, handle, epoch) }; return }
        val current = lease?.takeIf { it.cameraId == cameraId } ?: return
        current.handle = handle
        current.consumerEpoch = epoch
        presentation = CameraPresentation(current.cameraId, current.viewId, current.handle,
            current.consumerEpoch, current.purpose)
    }

    fun reserve(ticket: Long, viewId: Int, handle: String, facts: Int): RustCameraLease? {
        if (lease != null) return null
        val now = SystemVaultScheduler().now()
        val result = LifecycleResult.decode(NativeBridge.cameraReserve(ticket, viewId.toLong(), now, facts))
        cameraStatusOK(result.status)
        applyResult(result)
        if (result.status != VaultStatusCode.OK || result.reply != 0 || result.ticket == 0L) return null
        val current = CameraSnapshot.decode(NativeBridge.cameraSnapshot(result.ticket))
        val purpose = current?.let { CameraPurpose.fromRust(it.purpose) }
        if (current == null || purpose == null) {
            releaseUnattached(result.ticket)
            return null
        }
        val next = RustCameraLease(result.ticket, viewId, handle, ticket, current.consumerEpoch, purpose)
        lease = next
        snapshot = current
        presentation = CameraPresentation(next.cameraId, next.viewId, next.handle,
            next.consumerEpoch, next.purpose)
        closing = false
        hiddenReportedFor = 0
        closeFailureReportedFor = 0
        debugCloseFailureReports = 0
        debugCloseAttempts = 0
        debugFirstCloseAttemptMs = 0L
        debugSecondCloseAttemptMs = 0L
        closeReceiptFor = 0
        closeRetryScheduled = false
        closeRetryAttempt = 0
        closeRetryToken++
        applyingCloseFailure = false
        ingressOpenFor = 0L
        refusalNotified = null
        return next
    }

    fun attach(host: RustCameraHost, cameraId: Long): Boolean {
        val current = lease ?: return false
        if (current.cameraId != cameraId) return false
        this.host = host
        return true
    }

    fun detach(host: RustCameraHost) {
        if (this.host === host) this.host = null
    }

    fun abandonReserved(cameraId: Long) {
        onMain {
            val current = lease ?: return@onMain
            if (current.cameraId != cameraId) return@onMain
            if (host != null) { closeWithoutSnapshot(); return@onMain }
            releaseUnattached(cameraId)
        }
    }

    fun effect(effect: Int) {
        when (effect) {
            LifecycleEffect.CAMERA_CLOSE ->
                if (applyingCloseFailure) scheduleCloseRetry() else closeWithoutSnapshot()
            ScanSignal.CAMERA_CHANGED -> sync()
        }
    }

    /**
     * A stopped capture record joins the existing close owner. While a failed
     * close is being retried, or after its cleanup fault is already reported,
     * the scheduled retry alone owns the next physical attempt; a stop only
     * keeps the view hidden and the record failed. A real close request still
     * enters through [effect] and [closeWithoutSnapshot].
     */
    fun stopRecord(cameraId: Long) {
        if (!onMainNow()) { main.post { stopRecord(cameraId) }; return }
        val current = lease ?: return
        if (current.cameraId != cameraId || closeReceiptFor == cameraId) return
        if (closeRetryScheduled || closeFailureReportedFor == cameraId) return
        closeWithoutSnapshot()
    }

    /** bit 17: close whatever camera this process holds without reading the snapshot. */
    fun closeWithoutSnapshot(completion: ((Boolean) -> Unit)? = null) {
        if (!onMainNow()) { main.post { closeWithoutSnapshot(completion) }; return }
        val current = lease ?: run { completion?.invoke(false); return }
        if (closeReceiptFor == current.cameraId) { completion?.invoke(true); return }
        val target = host ?: run { completion?.invoke(false); return }
        if (closing) { completion?.let(closeWaiters::add); return }
        closing = true
        if (BuildConfig.DEBUG) {
            debugCloseAttempts++
            val now = System.nanoTime() / 1_000_000L
            if (debugCloseAttempts == 1) debugFirstCloseAttemptMs = now
            else if (debugCloseAttempts == 2) debugSecondCloseAttemptMs = now
        }
        val finish = { ok: Boolean ->
            closing = false
            actionBatch = null
            syncAgain = false
            val waiters = closeWaiters.toList().also { closeWaiters.clear() }
            val same = lease?.cameraId == current.cameraId
            if (same) {
                if (ok) {
                    closeReceiptFor = current.cameraId
                    val recovered = closeFailureReportedFor == current.cameraId
                    CameraSnapshot.decode(NativeBridge.cameraSnapshot(current.cameraId))?.let {
                        notifyRefusal(current.cameraId, it)
                    }
                    reportEvent(LifecycleEvent.CAMERA_CAPTURE_CLOSED, current.cameraId, 0)
                    if (recovered) {
                        // Already reported once as the covered cleanup fault.
                        closeRetryScheduled = false
                        closeRetryToken++
                    } else {
                        closeFailureReportedFor = 0
                        closeRetryScheduled = false
                        closeRetryAttempt = 0
                        closeRetryToken++
                        target.captureClosedReported(true)
                    }
                } else {
                    CameraSnapshot.decode(NativeBridge.cameraSnapshot(current.cameraId))?.let {
                        notifyRefusal(current.cameraId, it)
                    }
                    if (closeFailureReportedFor != current.cameraId) {
                        closeFailureReportedFor = current.cameraId
                        if (BuildConfig.DEBUG) debugCloseFailureReports++
                        applyingCloseFailure = true
                        reportEvent(
                            LifecycleEvent.CAMERA_WORK_FAILED, current.cameraId,
                            AdmissionFact.CLEANUP_FAULT,
                        )
                        applyingCloseFailure = false
                    }
                    target.captureClosedReported(false)
                    scheduleCloseRetry(current.cameraId)
                }
            }
            completion?.invoke(ok)
            waiters.forEach { runCatching { it(ok) } }
        }
        onMain {
            target.closeCameraPhysically { ok ->
                if (!onMainNow()) main.post { finish(ok) } else finish(ok)
            }
        }
    }

    /** Reads vault_camera_snapshot(0), executes pending actions in order and acks once when all are done. */
    fun sync() {
        if (!onMainNow()) { main.post { sync() }; return }
        if (syncing || actionBatch != null) { syncAgain = true; return }
        syncing = true
        try {
            var continueLoop = true
            while (continueLoop) {
                syncAgain = false
                val current = lease ?: break
                val next = CameraSnapshot.decode(NativeBridge.cameraSnapshot(0)) ?: break
                snapshot = next
                if (next.ticket == 0L) {
                    releaseLocal(current.cameraId)
                    break
                }
                if (next.ticket != current.cameraId) break
                current.consumerEpoch = next.consumerEpoch
                CameraPurpose.fromRust(next.purpose)?.let { current.purpose = it }
                presentation = CameraPresentation(current.cameraId, current.viewId, current.handle,
                    current.consumerEpoch, current.purpose)
                notifyRefusal(current.cameraId, next)
                if (next.phase == CameraPhase.ACTIVE) {
                    if (ingressOpenFor != current.cameraId) {
                        ingressOpenFor = current.cameraId
                        host?.openIngress(current.cameraId)
                    }
                } else ingressOpenFor = 0L
                if (next.phase == CameraPhase.RESERVED) host?.restartStart(current.cameraId)
                val actions = next.actions
                if (actions != 0) {
                    val target = host
                    val bits = order.filter { actions and it != 0 }
                    if (target == null || bits.isEmpty()) {
                        if (target == null) reportEvent(
                            LifecycleEvent.CAMERA_WORK_FAILED, current.cameraId, AdmissionFact.CLEANUP_FAULT,
                        )
                    } else {
                        actionBatch = ActionBatch(current.cameraId, next.revision, bits.size)
                        for (bit in bits) {
                            val once = java.util.concurrent.atomic.AtomicBoolean(false)
                            target.executeCameraAction(bit, next) {
                                if (!once.compareAndSet(false, true)) return@executeCameraAction
                                completeAction(current.cameraId, next.revision)
                            }
                        }
                    }
                }
                continueLoop = actionBatch == null && syncAgain
            }
        } finally {
            syncing = false
        }
        if (actionBatch == null && syncAgain) {
            syncAgain = false
            sync()
        }
    }

    private fun completeAction(cameraId: Long, revision: Int) {
        if (!onMainNow()) { main.post { completeAction(cameraId, revision) }; return }
        val batch = actionBatch ?: return
        if (batch.cameraId != cameraId || batch.revision != revision) return
        batch.remaining--
        if (batch.remaining > 0) return
        actionBatch = null
        val arg = (revision.toLong() shl 32) or cameraId
        reportEvent(LifecycleEvent.CAMERA_EFFECTS_DONE, cameraId, 0, arg)
        syncAgain = true
        if (!syncing) {
            syncAgain = false
            sync()
        }
    }

    fun reportEvent(event: Int, cameraId: Long, facts: Int, arg: Long = cameraId): LifecycleResult {
        val now = SystemVaultScheduler().now()
        val result = LifecycleResult.decode(NativeBridge.lifecycleEvent(event, now, facts, arg))
        cameraStatusOK(result.status)
        applyResult(result)
        return result
    }

    fun reportHiddenOnce(cameraId: Long, facts: Int = 0) {
        if (!onMainNow()) { main.post { reportHiddenOnce(cameraId, facts) }; return }
        if (hiddenReportedFor == cameraId) return
        hiddenReportedFor = cameraId
        reportEvent(LifecycleEvent.CAMERA_HIDDEN, cameraId, facts)
    }

    fun reportDisposed(cameraId: Long, facts: Int = 0) {
        if (!onMainNow()) { main.post { reportDisposed(cameraId, facts) }; return }
        hiddenReportedFor = cameraId
        reportEvent(LifecycleEvent.CAMERA_DISPOSED, cameraId, facts)
    }

    fun openIngress() {
        val current = lease ?: return
        openIngress(current.cameraId)
    }

    fun openIngress(cameraId: Long) {
        if (!onMainNow()) { main.post { openIngress(cameraId) }; return }
        val current = lease ?: return
        if (current.cameraId != cameraId) return
        // Ingress opens only once Rust itself reaches ACTIVE. If REBIND is
        // still running, the action completion refreshes the snapshot later.
        sync()
    }

    private fun applyResult(result: LifecycleResult) {
        val deliver = deliverResult
        if (deliver != null) {
            if (onMainNow()) deliver(result) else main.post { deliver(result) }
            return
        }
        if (result.effects and LifecycleEffect.CAMERA_CLOSE != 0) {
            if (applyingCloseFailure) scheduleCloseRetry() else closeWithoutSnapshot()
        }
        if (result.dirtyOwners and DirtyOwner.CAMERA != 0) sync()
    }

    private fun notifyRefusal(cameraId: Long, snapshot: CameraSnapshot) {
        if (snapshot.ticket != cameraId) return
        if (snapshot.refusal == 0) {
            if (refusalNotified?.first == cameraId) refusalNotified = null
            return
        }
        val key = cameraId to snapshot.refusal
        if (refusalNotified == key) return
        refusalNotified = key
        host?.cameraRefused(cameraId, snapshot.refusal)
    }

    private fun scheduleCloseRetry() {
        lease?.cameraId?.let(::scheduleCloseRetry)
    }

    private fun scheduleCloseRetry(cameraId: Long) {
        if (!onMainNow()) { main.post { scheduleCloseRetry(cameraId) }; return }
        if (closeReceiptFor == cameraId || closeRetryScheduled) return
        if (lease?.cameraId != cameraId || host == null) return
        closeRetryScheduled = true
        val shift = minOf(closeRetryAttempt, 6)
        closeRetryAttempt++
        val delay = minOf(5_000L, 100L shl shift)
        val token = closeRetryToken
        main.postDelayed({
            if (token != closeRetryToken) return@postDelayed
            closeRetryScheduled = false
            if (lease?.cameraId != cameraId || closeReceiptFor == cameraId) return@postDelayed
            closeWithoutSnapshot()
        }, delay)
    }

    private fun releaseUnattached(cameraId: Long) {
        // No host ever opened. Advance the reserved Rust slot through hidden,
        // physical close and release without running intermediate effects/sync.
        val now = SystemVaultScheduler().now()
        NativeBridge.lifecycleEvent(LifecycleEvent.CAMERA_DISPOSED, now, 0, cameraId)
        NativeBridge.lifecycleEvent(LifecycleEvent.CAMERA_CAPTURE_CLOSED, now, 0, cameraId)
        NativeBridge.lifecycleEvent(LifecycleEvent.CAMERA_RELEASED, now, 0, cameraId)
        if (CameraSnapshot.decode(NativeBridge.cameraSnapshot(0))?.ticket == 0L) releaseLocal(cameraId)
    }

    private fun releaseLocal(cameraId: Long) {
        if (lease?.cameraId != cameraId) return
        lease = null
        host = null
        snapshot = CameraSnapshot.EMPTY
        closing = false
        actionBatch = null
        ingressOpenFor = 0L
    }

    /** Native reports the real host release; Rust clears the slot on RELEASED. */
    fun releaseHost(cameraId: Long) {
        if (!onMainNow()) { main.post { releaseHost(cameraId) }; return }
        val current = lease?.takeIf { it.cameraId == cameraId } ?: return
        val ok = host?.releaseCameraHost() ?: false
        if (!ok) {
            reportEvent(
                LifecycleEvent.CAMERA_WORK_FAILED, current.cameraId, AdmissionFact.CLEANUP_FAULT,
            )
            return
        }
        reportEvent(LifecycleEvent.CAMERA_RELEASED, current.cameraId, 0)
        if (CameraSnapshot.decode(NativeBridge.cameraSnapshot(0))?.ticket == 0L) releaseLocal(cameraId)
    }

    private fun onMainNow(): Boolean = Looper.myLooper() == Looper.getMainLooper()
    private fun onMain(body: () -> Unit) {
        if (onMainNow()) body() else main.post(body)
    }
}
