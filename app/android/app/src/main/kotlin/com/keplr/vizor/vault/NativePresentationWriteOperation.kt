package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class NativePresentationWriteSnapshot(
    val ticket: Long,
    val action: Int,
    val revision: Int,
    val outcome: Int,
    val flags: Int = 0,
    val retryDelayMs: Long = 0L,
) {
    val releasePending: Boolean get() = flags and PresentationWriteFlag.RELEASE_PENDING != 0

    companion object {
        fun decode(packet: ByteArray?): NativePresentationWriteSnapshot {
            if (packet == null || packet.size != 32) throw IllegalStateException("presentation snapshot")
            val b = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            return NativePresentationWriteSnapshot(b.long, b.int, b.int, b.int, b.int, b.long)
        }
    }
}

internal class NativePresentationWriteWork(
    val status: Int,
    val work: Int,
    val revision: Int,
    val bytes: ByteArray,
) : AutoCloseable {
    override fun close() = bytes.fill(0)
}

internal interface NativePresentationWriteBackend {
    fun begin(ticket: Long, session: ByteArray, name: ByteArray, avatar: Int, nowMs: Long, facts: Int, clock: ByteArray): LifecycleResult
    fun snapshot(ticket: Long): NativePresentationWriteSnapshot
    fun work(ticket: Long): NativePresentationWriteWork
    fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun step(ticket: Long, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
}

internal object RustPresentationWriteNative : NativePresentationWriteBackend {
    private fun lifecycle(packet: ByteArray?): LifecycleResult = try {
        LifecycleResult.decode(packet)
    } finally { packet?.fill(0) }

    override fun begin(ticket: Long, session: ByteArray, name: ByteArray, avatar: Int, nowMs: Long, facts: Int, clock: ByteArray) =
        lifecycle(NativeBridge.presentationWriteBegin(ticket, session, name, avatar, nowMs, facts, clock))
    override fun snapshot(ticket: Long): NativePresentationWriteSnapshot {
        val p = NativeBridge.presentationWriteSnapshot(ticket)
        return try { NativePresentationWriteSnapshot.decode(p) } finally { p?.fill(0) }
    }
    override fun work(ticket: Long): NativePresentationWriteWork {
        val p = NativeBridge.presentationWriteWork(ticket) ?: throw VaultFailure(VaultFailureCode.NATIVE)
        try {
            if (p.size < 20) throw VaultFailure(VaultFailureCode.NATIVE)
            val b = ByteBuffer.wrap(p).order(ByteOrder.BIG_ENDIAN)
            val status = b.int; val work = b.int; val rev = b.int; b.int
            val len = b.int
            if (len < 0 || len != b.remaining() || len > 128) throw VaultFailure(VaultFailureCode.NATIVE)
            return NativePresentationWriteWork(status, work, rev, ByteArray(len).also(b::get))
        } finally { p.fill(0) }
    }
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long) =
        lifecycle(NativeBridge.presentationWriteWorkDone(ticket, work, status, revision, bytes, nowMs))
    override fun step(ticket: Long, nowMs: Long) =
        lifecycle(NativeBridge.presentationWriteStep(ticket, nowMs))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long) =
        lifecycle(NativeBridge.presentationWriteCancel(ticket, reason, nowMs))
    override fun ackAction(ticket: Long, revision: Int, nowMs: Long) =
        lifecycle(NativeBridge.presentationWriteAckAction(ticket, revision, nowMs))
}

internal fun presentationWriteIsFailure(outcome: Int): Boolean =
    outcome != PresentationWriteOutcome.COMPLETED && outcome != PresentationWriteOutcome.CHANGED

internal fun retirementOutcomeName(outcome: Int): String = when (outcome) {
    RetirementOutcome.REMOVED -> "removed"
    RetirementOutcome.CANCELLED -> "cancelled"
    RetirementOutcome.ABSENT -> "absent"
    else -> "error"
}

internal fun retirementOutcomeIsError(outcome: Int): Boolean =
    outcome !in setOf(RetirementOutcome.REMOVED, RetirementOutcome.CANCELLED, RetirementOutcome.ABSENT)

internal fun mapRustRetirementOutcome(outcome: Int, targetCurrent: Boolean): Int {
    val packet = NativeBridge.retirementResult(outcome, if (targetCurrent) 1 else 0)
        ?: return RetirementOutcome.STORAGE
    try {
        if (packet.size != 12) return RetirementOutcome.STORAGE
        val b = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
        return if (b.int != VaultStatusCode.OK) RetirementOutcome.STORAGE else b.int
    } finally { packet.fill(0) }
}

/** Thin relay for Rust `vault_presentation_write_*`. Reuses S6a's
 * `NativeCredentialEffects` and `PrivateWorkEffects`; holds no second timer
 * and treats `CHANGED` (11) as durable success for the user. */
internal class NativePresentationWriteOperation(
    private val workEffects: PrivateWorkEffects,
    private val effects: NativeCredentialEffects,
    private val backend: NativePresentationWriteBackend = RustPresentationWriteNative,
    private val onTerminal: (Int) -> Unit,
) {
    private val work = workEffects.begin(PrivateWorkCode.CREDENTIAL) { reason ->
        retire(when (reason) {
            PrivateWorkRetirement.LOCK -> "lock"
            PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background"
            else -> "selectionReplaced"
        })
    } ?: throw VaultFailure(VaultFailureCode.BUSY)
    val ticket: Long get() = work.ticket

    private var started = false
    private var disposed = false
    private var workerBusy = false
    private var dispatching = false
    private var terminalDone = false
    private var terminalConfirmed = true
    private var terminalAcked = false
    private var retryTimer: AutoCloseable? = null
    private var retryWaitMs = 0L
    private var pendingCancelReason: Int? = null

    val hasPrivateWork: Boolean get() = !terminalDone && !disposed

    fun start(session: ByteArray, name: ByteArray, avatar: Int) {
        check(!started)
        started = true
        val res = try {
            backend.begin(ticket, session, name, avatar, effects.now(), effects.facts(), effects.clock())
        } catch (_: Exception) {
            LifecycleResult.lost
        } finally {
            session.fill(0)
            name.fill(0)
        }
        effects.apply(res)
        dispatch()
    }

    fun nativeChanged() = dispatch()
    fun resume() { if (!disposed && !terminalDone) dispatch() }

    fun cancel(reason: Int) {
        if (disposed || terminalDone) return
        if (workerBusy) {
            pendingCancelReason = reason
            return
        }
        workerBusy = true
        val ok = runCatching {
            effects.worker {
                val res = try { backend.cancel(ticket, reason, effects.now()) }
                catch (_: Exception) { LifecycleResult.lost }
                effects.main {
                    workerBusy = false
                    pendingCancelReason = null
                    effects.apply(res)
                    dispatch()
                }
            }
        }.isSuccess
        if (!ok) {
            workerBusy = false
            finish(PresentationWriteOutcome.CLEANUP_UNCERTAIN)
        }
    }

    fun retire(reason: String) {
        cancel(when (reason) {
            "lock" -> PresentationWriteReason.LOCK
            "background" -> PresentationWriteReason.BACKGROUND
            "expired" -> PresentationWriteReason.EXPIRED
            "detached" -> PresentationWriteReason.DETACHED
            "capture" -> PresentationWriteReason.CAPTURE
            else -> PresentationWriteReason.USER
        })
    }

    fun close() {
        if (disposed) return
        disposed = true
        clearRetry()
        runCatching { work.end(terminalConfirmed) }
    }

    private fun clearRetry() {
        runCatching { retryTimer?.close() }
        retryTimer = null
        retryWaitMs = 0L
    }

    private fun scheduleRetry(delayMs: Long) {
        if (retryTimer != null && retryWaitMs == delayMs) return
        clearRetry()
        retryWaitMs = delayMs
        retryTimer = effects.schedule(delayMs) {
            retryTimer = null
            retryWaitMs = 0L
            if (!disposed) {
                effects.wake()
                dispatch()
            }
        }
    }

    private fun dispatch() {
        if (disposed || dispatching || !started || workerBusy || terminalDone) return
        dispatching = true
        try {
            val snap = try { backend.snapshot(ticket) } catch (_: Exception) {
                cancel(PresentationWriteReason.USER); return
            }
            if (snap.ticket != ticket) {
                finish(if (snap.outcome != PresentationWriteOutcome.NONE) snap.outcome else PresentationWriteOutcome.STORAGE)
                return
            }
            if (snap.retryDelayMs > 0L) {
                scheduleRetry(snap.retryDelayMs)
                return
            }
            clearRetry()
            if (snap.action == 0) {
                if (snap.outcome != PresentationWriteOutcome.NONE) {
                    if (snap.releasePending) return
                    if (!terminalAcked) {
                        terminalAcked = true
                        val ack = try { backend.ackAction(ticket, snap.revision, effects.now()) }
                        catch (_: Exception) { LifecycleResult.lost }
                        effects.apply(ack)
                    }
                    finish(snap.outcome)
                }
                return
            }
            when (snap.action) {
                PresentationWriteAction.ROOT_READ, PresentationWriteAction.STEP ->
                    runWorkerAction(snap.action, snap.revision)
                PresentationWriteAction.CANCEL -> cancel(PresentationWriteReason.EXPIRED)
                else -> cancel(PresentationWriteReason.USER)
            }
        } finally { dispatching = false }
    }

    private fun runWorkerAction(action: Int, revision: Int) {
        workerBusy = true
        val ok = runCatching {
            effects.worker {
                val res = try {
                    if (action == PresentationWriteAction.STEP) {
                        backend.step(ticket, effects.now())
                    } else {
                        backend.work(ticket).use { w ->
                            when (w.work) {
                                PresentationWriteWork.ROOT_READ -> {
                                    val root = runCatching { effects.readRoot(null) }.getOrNull()
                                    if (root == null) {
                                        backend.workDone(ticket, w.work, PresentationWriteWorkResult.FAILED, revision, ByteArray(0), effects.now())
                                    } else {
                                        try { backend.workDone(ticket, w.work, PresentationWriteWorkResult.OK, revision, root, effects.now()) }
                                        finally { root.fill(0) }
                                    }
                                }
                                else -> backend.workDone(ticket, w.work, PresentationWriteWorkResult.FAILED, revision, ByteArray(0), effects.now())
                            }
                        }
                    }
                } catch (_: Exception) { LifecycleResult.lost }
                effects.main {
                    workerBusy = false
                    val queued = pendingCancelReason.also { pendingCancelReason = null }
                    if (res.status != VaultStatusCode.OK && res.reply == PresentationWriteOutcome.NONE) {
                        dispatch()
                    } else {
                        effects.apply(res)
                        if (queued != null && !terminalDone) cancel(queued) else dispatch()
                    }
                }
            }
        }.isSuccess
        if (!ok) {
            workerBusy = false
            finish(PresentationWriteOutcome.CLEANUP_UNCERTAIN)
        }
    }

    private fun finish(outcome: Int) {
        if (terminalDone) return
        terminalDone = true
        terminalConfirmed = outcome != PresentationWriteOutcome.CLEANUP_UNCERTAIN && outcome != PresentationWriteOutcome.STORAGE
        clearRetry()
        onTerminal(outcome)
        close()
    }
}
