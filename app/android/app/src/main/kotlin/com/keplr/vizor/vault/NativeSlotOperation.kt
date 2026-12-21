package com.keplr.vizor.vault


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
                val b = p.packetReader()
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
    protected val relay = RustOwnerRelay<SlotSnapshot>(
        outcomeStorage, outcomeUncertain, effects::blockStorage, effects::apply,
    )
    protected var terminalDone = false
    private var terminalConfirmed = true
    protected var pendingCancelReason: Int? = null

    override val hasPrivateWork: Boolean get() = !terminalDone && !disposed
    override fun nativeChanged() = dispatch()
    override fun resume() { if (!disposed && !terminalDone) dispatch() }

    protected abstract fun cancelReasonFor(reason: String): Int
    protected abstract fun readSnapshot(): SlotSnapshot
    protected abstract fun ackTerminal(revision: Int): LifecycleResult
    protected abstract fun cancelCall(reason: Int): LifecycleResult
    protected abstract fun dispatchAction(snap: SlotSnapshot)
    protected abstract fun onFinish(outcome: Int)
    protected open fun onCleanup() = Unit

    override fun close() {
        if (disposed) return
        disposed = true
        relay.clearRetry()
        onCleanup()
        runCatching { work.end(terminalConfirmed) }
        onSettled(this)
    }

    protected open fun onSnapshot(snap: SlotSnapshot) = Unit

    protected fun handleBegin(result: LifecycleResult, refusals: IntRange, invalidRequest: Int) {
        // A refused begin has no snapshot for this ticket. Keep reentrant effects
        // from reading another owner's slot.
        if (result.status == VaultStatusCode.INVALID_INPUT && result.reply == invalidRequest) {
            effects.apply(result)
            finish(invalidRequest)
            return
        }
        relay.apply(result)
        when {
            result.status != VaultStatusCode.OK -> finish(outcomeStorage)
            result.reply in refusals -> finish(result.reply)
            result.reply != outcomeNone -> finish(outcomeStorage)
            else -> { started = true; dispatch() }
        }
    }

    protected fun dispatch(): Unit = relay.driveSlot(
        ticket, effects,
        active = { !disposed && started && !relay.workerBusy && !terminalDone },
        snapshot = {
            try { readSnapshot() } catch (_: Exception) { startCancel(cancelReasonFor("user")); null }
        },
        missing = { finish(if (it.outcome != outcomeNone) it.outcome else outcomeStorage) },
        onSnapshot = ::onSnapshot,
        wake = { if (!disposed) { effects.wake(); nativeChanged() } },
        ack = ::ackTerminal, finish = ::finish, action = ::dispatchAction,
    )

    protected fun runWorker(block: () -> LifecycleResult, onDone: (LifecycleResult) -> Unit) =
        relay.runWorker(effects, { finish(outcomeUncertain) }, block, onDone)

    protected fun completeWorker(result: LifecycleResult) {
        val queued = pendingCancelReason.also { pendingCancelReason = null }
        if (result.status != VaultStatusCode.OK && result.reply == outcomeNone) {
            relay.observe(result.reply, result.status)
            dispatch()
            return
        }
        relay.apply(result)
        if (queued != null && !terminalDone) startCancel(queued) else dispatch()
    }

    protected fun startCancel(reason: Int) {
        if (disposed || terminalDone) return
        if (relay.workerBusy) { pendingCancelReason = reason; return }
        runWorker({ cancelCall(reason) }) { res ->
            pendingCancelReason = null
            relay.apply(res)
            dispatch()
        }
    }

    protected fun finish(outcome: Int) {
        if (terminalDone) return
        terminalDone = true
        relay.observe(outcome)
        terminalConfirmed = !relay.storageFault
        relay.clearRetry()
        onCleanup()
        onFinish(relay.terminal(outcome))
        close()
    }
}
