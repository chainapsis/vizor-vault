package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class SlotSnapshot(
    val ticket: Long,
    val action: Int,
    val revision: Int,
    val outcome: Int,
    val releasePending: Boolean,
    val retryDelayMs: Long,
)

internal class NativeSlotWork(
    val status: Int,
    val work: Int,
    val revision: Int,
    val bytes: ByteArray,
) : AutoCloseable {
    override fun close() = bytes.fill(0)

    companion object {
        fun decode(packet: ByteArray?): NativeSlotWork {
            val p = packet ?: throw VaultFailure(VaultFailureCode.NATIVE)
            try {
                if (p.size < 20) throw VaultFailure(VaultFailureCode.NATIVE)
                val b = ByteBuffer.wrap(p).order(ByteOrder.BIG_ENDIAN)
                val status = b.int; val work = b.int; val rev = b.int; b.int
                val len = b.int
                if (len < 0 || len != b.remaining() || len > 128) throw VaultFailure(VaultFailureCode.NATIVE)
                return NativeSlotWork(status, work, rev, ByteArray(len).also(b::get))
            } finally { p.fill(0) }
        }
    }
}

internal fun decodeSlotLifecycle(packet: ByteArray?): LifecycleResult = try {
    LifecycleResult.decode(packet)
} finally { packet?.fill(0) }

/** Shared Rust-relay machinery for single-slot S6c owners (`settings`, `presentation_write`). */
internal abstract class NativeSlotOperation(
    workEffects: PrivateWorkEffects,
    protected val effects: NativeCredentialEffects,
    private val outcomeNone: Int,
    private val outcomeStorage: Int,
    private val outcomeUncertain: Int,
    private val onSettled: (NativeSlotOperation) -> Unit,
) : CredentialRegistrySlot {
    private val work = workEffects.begin(PrivateWorkCode.CREDENTIAL) { reason ->
        retire(when (reason) {
            PrivateWorkRetirement.LOCK -> "lock"
            PrivateWorkRetirement.BACKGROUND, PrivateWorkRetirement.INACTIVE -> "background"
            else -> "selectionReplaced"
        })
    } ?: throw VaultFailure(VaultFailureCode.BUSY)
    val ticket: Long get() = work.ticket

    protected var started = false
    protected var disposed = false
    protected var workerBusy = false
    private var dispatching = false
    private var recheckPending = false
    protected var terminalDone = false
    private var terminalConfirmed = true
    private var terminalAcked = false
    private var retryTimer: AutoCloseable? = null
    private var retryWaitMs = 0L
    protected var pendingCancelReason: Int? = null

    override val hasPrivateWork: Boolean get() = !terminalDone && !disposed
    override fun nativeChanged() = dispatch()
    override fun resume() { if (!disposed && !terminalDone) dispatch() }

    protected abstract fun cancelReasonFor(reason: String): Int
    protected abstract fun readSnapshot(): SlotSnapshot
    protected abstract fun ackTerminal(revision: Int): LifecycleResult
    protected abstract fun cancelCall(reason: Int): LifecycleResult
    protected abstract fun dispatchAction(snap: SlotSnapshot)
    protected abstract fun isConfirmedOutcome(outcome: Int): Boolean
    protected abstract fun onFinish(outcome: Int)
    protected open fun onCleanup() = Unit

    override fun close() {
        if (disposed) return
        disposed = true
        clearRetry()
        onCleanup()
        runCatching { work.end(terminalConfirmed) }
        onSettled(this)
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
            if (!disposed) { effects.wake(); dispatch() }
        }
    }

    protected open fun onSnapshot(snap: SlotSnapshot) = Unit

    protected fun handleBegin(result: LifecycleResult, invalid: Int, refusals: IntRange) {
        // A refused begin has no snapshot for this ticket. Keep reentrant effects
        // from reading another owner's slot.
        effects.apply(result)
        when {
            result.status == VaultStatusCode.INTERNAL -> finish(outcomeStorage)
            result.reply in refusals -> finish(result.reply)
            result.status == VaultStatusCode.INVALID_INPUT -> finish(invalid)
            result.status != VaultStatusCode.OK || result.reply != outcomeNone -> finish(outcomeStorage)
            else -> { started = true; dispatch() }
        }
    }

    protected fun dispatch() {
        if (disposed || !started || workerBusy || terminalDone) return
        if (dispatching) { recheckPending = true; return }
        dispatching = true
        try {
            do {
                recheckPending = false
                val snap = try { readSnapshot() } catch (_: Exception) {
                    startCancel(cancelReasonFor("user")); return
                }
                if (snap.ticket != ticket) {
                    finish(if (snap.outcome != outcomeNone) snap.outcome else outcomeStorage)
                    return
                }
                onSnapshot(snap)
                if (snap.retryDelayMs > 0L) {
                    scheduleRetry(snap.retryDelayMs)
                    return
                }
                clearRetry()
                if (snap.action == 0) {
                    if (snap.outcome != outcomeNone) {
                        if (snap.releasePending) return
                        if (!terminalAcked) {
                            terminalAcked = true
                            val ack = try { ackTerminal(snap.revision) } catch (_: Exception) { LifecycleResult.lost }
                            effects.apply(ack)
                            if (recheckPending && !disposed && !workerBusy && !terminalDone) continue
                        }
                        finish(snap.outcome)
                    }
                    return
                }
                dispatchAction(snap)
            } while (recheckPending && !disposed && !workerBusy && !terminalDone)
        } finally { dispatching = false }
    }

    protected fun runWorker(block: () -> LifecycleResult, onDone: (LifecycleResult) -> Unit) {
        workerBusy = true
        val ok = runCatching {
            effects.worker {
                val res = try { block() } catch (_: Exception) { LifecycleResult.lost }
                effects.main { workerBusy = false; onDone(res) }
            }
        }.isSuccess
        if (!ok) {
            workerBusy = false
            finish(outcomeUncertain)
        }
    }

    protected fun startCancel(reason: Int) {
        if (disposed || terminalDone) return
        if (workerBusy) { pendingCancelReason = reason; return }
        runWorker({ cancelCall(reason) }) { res ->
            pendingCancelReason = null
            effects.apply(res)
            dispatch()
        }
    }

    protected fun finish(outcome: Int) {
        if (terminalDone) return
        terminalDone = true
        terminalConfirmed = isConfirmedOutcome(outcome)
        clearRetry()
        onCleanup()
        onFinish(outcome)
        close()
    }
}
