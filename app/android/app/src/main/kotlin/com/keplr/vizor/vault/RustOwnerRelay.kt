package com.keplr.vizor.vault

// A failed bridge call carries a lifecycle reply, not an owner outcome.
internal fun LifecycleResult.ownerReply(storage: Int) =
    if (status == VaultStatusCode.OK) reply else storage

internal fun LifecycleResult.credentialOutcomeOrStorage() =
    if (status == VaultStatusCode.INVALID_INPUT && reply == CredentialOutcome.INVALID_REQUEST) reply
    else ownerReply(CredentialOutcome.STORAGE)

/** Main-thread pump. A dirty notification requests a fresh Rust snapshot, never a replay
 * of the last action. Each instance belongs to one ticket and one outcome namespace. */
internal class RustOwnerRelay<S>(
    private val storage: Int,
    private val uncertain: Int,
    private val latch: () -> Unit,
    private val publish: (LifecycleResult) -> Unit,
) {
    private var draining = false
    private var dirty = false
    private var terminalRevision: Int? = null
    // Retain the actual Rust fault across a subsequent cancellation receipt.
    private var faultOutcome: Int? = null
    fun terminal(outcome: Int): Int = faultOutcome ?: outcome

    var storageFault = false
        private set

    fun observe(outcome: Int, status: Int = VaultStatusCode.OK) {
        if (faultOutcome != uncertain) {
            if (status != VaultStatusCode.OK) faultOutcome = storage
            else if (outcome == storage || outcome == uncertain) faultOutcome = outcome
        }
        if (!storageFault && faultOutcome != null) {
            storageFault = true
            latch()
        }
    }

    // Only a documented ABSENT receipt may omit the ticket on a clean close.
    fun observeReceipt(ticket: Long, received: Long?, outcome: Int?, absent: Int) {
        if (outcome == null || (received != ticket && !(received == 0L && outcome == absent)))
            observe(storage)
        else observe(outcome)
    }

    fun apply(result: LifecycleResult) {
        observe(result.reply, result.status)
        publish(result)
    }

    // Claim before applying the ACK. Lifecycle effects may synchronously dirty this owner.
    fun acknowledge(revision: Int, retireAction: Boolean = false, ack: (Int) -> LifecycleResult): LifecycleResult? {
        if (terminalRevision != null && (!retireAction || terminalRevision == revision)) return null
        terminalRevision = revision
        val result = try { ack(revision) } catch (_: Exception) { LifecycleResult.lost }
        apply(result)
        return result
    }

    val needsRefresh get() = dirty

    fun drain(
        active: () -> Boolean,
        snapshot: () -> S?,
        deferDirty: (() -> Unit)? = null,
        consume: (S) -> Unit,
    ): Boolean {
        if (!active()) return false
        if (draining) { dirty = true; return false }
        draining = true
        try {
            do {
                dirty = false
                val next = snapshot() ?: return false
                consume(next)
            } while (dirty && deferDirty == null && active())
        } finally {
            draining = false
            if (dirty && active()) deferDirty?.invoke()
        }
        return true
    }

    var workerBusy = false
        private set

    /** Keep the claim live until the worker hands ownership back to main. */
    fun runWorker(
        effects: NativeCredentialEffects,
        rejected: () -> Unit,
        work: () -> LifecycleResult,
        done: (LifecycleResult) -> Unit,
    ) {
        workerBusy = true
        try {
            effects.worker {
                val result = try { work() } catch (_: Exception) { LifecycleResult.lost }
                effects.main {
                    workerBusy = false
                    done(result)
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            workerBusy = false
            rejected()
        }
    }

    /** Borrow an owned OS result only for work_done, including a throwing JNI call. */
    inline fun withErasedBytes(bytes: ByteArray, report: (ByteArray) -> LifecycleResult): LifecycleResult =
        try { report(bytes) } finally { bytes.fill(0) }

    private var retry: AutoCloseable? = null
    private var delay = 0L
    private var wakeToken: Any? = null
    fun clearRetry() {
        wakeToken = null
        val previous = retry
        retry = null
        delay = 0
        runCatching { previous?.close() }
    }

    fun waitForWake(ms: Long, effects: NativeCredentialEffects, wake: () -> Unit) {
        if (retry != null && delay == ms) return
        clearRetry()
        delay = ms
        val token = Any()
        wakeToken = token
        try {
            retry = effects.schedule(ms) {
                if (wakeToken !== token) return@schedule
                wakeToken = null
                retry = null
                delay = 0
                wake()
            }
        } catch (_: Exception) {
            clearRetry()
            effects.main(wake)
        }
    }
}

/** Credential, settings and presentation share the same single-slot release protocol.
 * Rust owns deadlines, work kinds and cancellation. Never ACK a held release. */
internal fun RustOwnerRelay<SlotSnapshot>.driveSlot(
    ticket: Long,
    effects: NativeCredentialEffects,
    active: () -> Boolean,
    snapshot: () -> SlotSnapshot?,
    missing: (SlotSnapshot) -> Unit,
    waitForRetry: (SlotSnapshot) -> Boolean = { it.retryDelayMs > 0 },
    onSnapshot: (SlotSnapshot) -> Unit = {},
    wake: () -> Unit,
    ack: (Int) -> LifecycleResult,
    finish: (Int) -> Unit,
    action: (SlotSnapshot) -> Unit,
) {
    drain(active, snapshot) { snap ->
        if (snap.ticket != ticket) { missing(snap); return@drain }
        onSnapshot(snap)
        if (waitForRetry(snap)) {
            waitForWake(snap.retryDelayMs, effects, wake)
            return@drain
        }
        clearRetry()
        if (snap.action != 0) action(snap)
        else if (snap.outcome != 0 && !snap.releasePending) {
            observe(snap.outcome)
            acknowledge(snap.revision, ack = ack)
            if (!needsRefresh) finish(terminal(snap.outcome))
        }
    }
}
