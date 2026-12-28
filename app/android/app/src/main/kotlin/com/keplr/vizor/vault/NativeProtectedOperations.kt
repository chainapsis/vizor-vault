package com.keplr.vizor.vault


internal data class ProtectedSnapshot(
    val ticket: Long, val kind: Int, val phase: Int, val action: Int, val revision: Int,
    val outcome: Int, val flags: Int, val deadlineMs: Long, val retryDelayMs: Long,
)

internal data class RevealReadResult(val status: Int, val outcome: Int, val revision: Int, val bytes: ByteArray) {
    fun erase() = bytes.fill(0)
    companion object {
        fun decode(packet: ByteArray?): RevealReadResult {
            val p = packet ?: throw VaultFailure(VaultFailureCode.NATIVE)
            try {
                val size = RevealReadResultPacket.BYTE_SIZE
                if (p.size < size) throw VaultFailure(VaultFailureCode.NATIVE)
                val header = RevealReadResultPacket.decode(p.copyOfRange(0, size))
                    ?: throw VaultFailure(VaultFailureCode.NATIVE)
                return RevealReadResult(header.status, header.outcome, header.revision, p.copyOfRange(size, p.size))
            } finally { p.fill(0) }
        }
    }
}

internal fun decodeProtectedLifecycle(p: ByteArray?): LifecycleResult = try { LifecycleResult.decode(p) } finally { p?.fill(0) }

internal fun protectedFailureCode(outcome: Int): VaultFailureCode = when (outcome) {
    ProtectedOutcome.CANCELLED, ProtectedOutcome.ABSENT, ProtectedOutcome.INTERRUPTED -> VaultFailureCode.CANCELLED
    ProtectedOutcome.INACTIVE -> VaultFailureCode.INACTIVE
    ProtectedOutcome.EXPIRED -> VaultFailureCode.EXPIRED
    ProtectedOutcome.LOCKED -> VaultFailureCode.CANCELLED
    ProtectedOutcome.BUSY -> VaultFailureCode.BUSY
    ProtectedOutcome.DENIED -> VaultFailureCode.DENIED
    ProtectedOutcome.INVALID_REQUEST -> VaultFailureCode.INVALID_INPUT
    ProtectedOutcome.STORAGE, ProtectedOutcome.CLEANUP_UNCERTAIN -> VaultFailureCode.STORAGE
    else -> VaultFailureCode.NATIVE
}

internal interface RevealBackend {
    fun begin(ticket: Long, intent: Int, nowMs: Long, facts: Int): LifecycleResult
    fun snapshot(ticket: Long): ProtectedSnapshot
    fun step(ticket: Long, step: Int, nowMs: Long): LifecycleResult
    fun store(ticket: Long, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun read(ticket: Long, nowMs: Long): RevealReadResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
}

internal object RustRevealBackend : RevealBackend {
    override fun begin(ticket: Long, intent: Int, nowMs: Long, facts: Int) = decodeProtectedLifecycle(NativeBridge.protectedRevealBegin(ticket, intent, nowMs, facts))
    override fun snapshot(ticket: Long) = RevealSnapshotPacket.decode(NativeBridge.protectedRevealSnapshot(ticket))?.let {
        ProtectedSnapshot(it.ticket, it.intent, it.phase, it.action, it.revision, it.outcome, it.flags, it.deadlineMs, it.retryDelayMs)
    } ?: throw VaultFailure(VaultFailureCode.NATIVE)
    override fun step(ticket: Long, step: Int, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedRevealStep(ticket, step, nowMs))
    override fun store(ticket: Long, bytes: ByteArray, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedRevealStore(ticket, bytes, nowMs))
    override fun read(ticket: Long, nowMs: Long) = RevealReadResult.decode(NativeBridge.protectedRevealRead(ticket, nowMs))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedRevealCancel(ticket, reason, nowMs))
    override fun ack(ticket: Long, revision: Int, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedRevealAck(ticket, revision, nowMs))
}

internal interface SwitchBackend {
    fun bindCurrent(generation: ByteArray): Int
    fun begin(ticket: Long, target: Int, nowMs: Long, facts: Int): LifecycleResult
    fun snapshot(ticket: Long): ProtectedSnapshot
    fun step(ticket: Long, step: Int, status: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
}

internal object RustSwitchBackend : SwitchBackend {
    override fun bindCurrent(generation: ByteArray) = NativeBridge.networkBindCurrent(generation)
    override fun begin(ticket: Long, target: Int, nowMs: Long, facts: Int) = decodeProtectedLifecycle(NativeBridge.protectedSwitchBegin(ticket, target, nowMs, facts))
    override fun snapshot(ticket: Long) = SwitchSnapshotPacket.decode(NativeBridge.protectedSwitchSnapshot(ticket))?.let {
        ProtectedSnapshot(it.ticket, it.target, it.phase, it.action, it.revision, it.outcome, it.flags, it.deadlineMs, it.retryDelayMs)
    } ?: throw VaultFailure(VaultFailureCode.NATIVE)
    override fun step(ticket: Long, step: Int, status: Int, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedSwitchStep(ticket, step, status, nowMs))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedSwitchCancel(ticket, reason, nowMs))
    override fun ack(ticket: Long, revision: Int, nowMs: Long) = decodeProtectedLifecycle(NativeBridge.protectedSwitchAck(ticket, revision, nowMs))
}

/** Re-reads the exact dirty owner, including during dispatch/ack. */
internal abstract class ProtectedRelay(
    val ticket: Long,
    protected val nowMs: () -> Long,
    apply: (LifecycleResult) -> Unit,
    private val releasePendingFlag: Int,
    private val retireAction: Int,
    private val onTerminal: (Int) -> Unit,
    private val onClose: () -> Unit = {},
) : AutoCloseable {
    companion object {
        @Volatile internal var observedAck: ((Boolean) -> Unit)? = null
    }
    protected var closed = false
    protected var completed = false
        private set
    protected val relay = RustOwnerRelay<ProtectedSnapshot>(
        ProtectedOutcome.STORAGE, ProtectedOutcome.CLEANUP_UNCERTAIN,
        { AndroidVaultStorageGate.process.block() }, apply,
    )
    protected fun apply(result: LifecycleResult) = relay.apply(result)
    var onFailure: ((Long, VaultFailureCode) -> Unit)? = null
    private var lastActionRevision: Int? = null
    protected abstract fun readSnapshot(): ProtectedSnapshot
    protected abstract fun ackTerminal(revision: Int): LifecycleResult
    protected abstract fun cancelForClose()
    protected open fun onAction(snap: ProtectedSnapshot) = Unit
    protected open fun isTerminal(snap: ProtectedSnapshot) = snap.outcome != ProtectedOutcome.NONE
    protected open fun afterDispatch() = Unit

    private fun fault() {
        relay.observe(ProtectedOutcome.STORAGE)
        val notify = onFailure
        onFailure = null
        notify?.invoke(ticket, VaultFailureCode.STORAGE)
    }

    protected fun checkedSnapshot(notification: Boolean = false): ProtectedSnapshot? {
        val snap = try { readSnapshot() } catch (_: Exception) { null }
        if (snap?.ticket == ticket) return snap
        // A broadcast for another live ticket grants no access to this one.
        if (notification && snap != null && snap.ticket != 0L) return null
        fault()
        close()
        return null
    }

    // Use the exact Rust submission window, including time already spent on proof.
    fun submittedDeadline(): Long {
        val snap = checkedSnapshot() ?: return Long.MIN_VALUE
        return snap.deadlineMs.takeIf { snap.outcome == ProtectedOutcome.NONE && it > 0 } ?: Long.MIN_VALUE
    }

    fun nativeChanged() = dispatch(notification = true)
    protected fun dispatch(notification: Boolean = false) {
        val drained = relay.drain(
            active = { !closed },
            snapshot = { checkedSnapshot(notification) },
        ) { snap ->
            relay.observe(snap.outcome)
            if (snap.outcome == ProtectedOutcome.EXPIRED || relay.storageFault) {
                onFailure?.invoke(ticket, if (relay.storageFault) VaultFailureCode.STORAGE else protectedFailureCode(snap.outcome))
                onFailure = null
            }
            if (snap.retryDelayMs > 0L || closed) return@drain
            onAction(snap)
            if (closed) return@drain
            val held = snap.flags and releasePendingFlag != 0
            if (snap.action == retireAction && held) return@drain
            if (isTerminal(snap) && !held) {
                val ack = relay.acknowledge(snap.revision, snap.action == retireAction, ::ackTerminal)
                if (BuildConfig.BUILD_TYPE == "e2e" && snap.outcome == ProtectedOutcome.COMPLETED &&
                    ack?.status == VaultStatusCode.OK &&
                    ack.dirtyOwners and (if (this is NativeRevealRelay) DirtyOwner.REVEAL else DirtyOwner.SWITCH) == 0) {
                    observedAck?.invoke(this is NativeRevealRelay)
                }
                if (relay.needsRefresh) return@drain
                completed = snap.outcome == ProtectedOutcome.COMPLETED && !relay.storageFault
                closed = true
                onTerminal(relay.terminal(snap.outcome))
            } else if (snap.action != 0 && snap.revision != lastActionRevision) {
                lastActionRevision = snap.revision
                apply(try { ackTerminal(snap.revision) } catch (_: Exception) { LifecycleResult.lost })
                if (relay.storageFault) { fault(); close() }
            }
        }
        if (drained && !relay.needsRefresh) afterDispatch()
    }

    protected fun cancelAndRetire(cancel: () -> LifecycleResult, terminalPhase: Int) {
        // Reads and SHOW are fenced before cancel can reenter lifecycle delivery.
        apply(try { cancel() } catch (_: Exception) { LifecycleResult.lost })
        val snap = checkedSnapshot() ?: return
        if (snap.ticket == ticket && snap.phase == terminalPhase && snap.action == retireAction &&
            snap.outcome != ProtectedOutcome.NONE && snap.flags and releasePendingFlag == 0 && snap.retryDelayMs == 0L) {
            relay.observe(snap.outcome)
            relay.acknowledge(snap.revision, true, ::ackTerminal)
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        try { cancelForClose() } catch (_: Exception) { fault() }
        finally {
            if (relay.storageFault) fault()
            try { onClose() } catch (_: Exception) { fault() }
        }
    }
}

/** Thin relay for Rust `vault_protected_reveal_*`; replaces `AccountRevealObservationOwner`. */
internal class NativeRevealRelay(
    val id: String, ticket: Long, private val engine: Any, nowMs: () -> Long, apply: (LifecycleResult) -> Unit,
    private val current: () -> Boolean, private val onShow: () -> Unit = {}, onTerminal: (Int) -> Unit = {},
    private val backend: RevealBackend = RustRevealBackend, onClose: () -> Unit = {},
) : ProtectedRelay(ticket, nowMs, apply, RevealFlag.RELEASE_PENDING, RevealAction.RETIRE, onTerminal, onClose) {
    private var lastShownRev = -1
    private var renderedDisplay: ByteArray? = null
    // Rust retires its raw buffer before Flutter reads the separately rendered image.
    private var rawConsumed = false
    private var displayConsumed = false
    fun begin(intent: Int, facts: Int) = backend.begin(ticket, intent, nowMs(), facts).also {
        apply(it)
        if (it.status == VaultStatusCode.OK && it.reply == ProtectedOutcome.NONE) dispatch()
    }
    private fun accept(result: LifecycleResult) {
        apply(result)
        dispatch()
        if (relay.storageFault) throw VaultFailure(VaultFailureCode.STORAGE)
        if (!result.acceptedFor(ticket)) throw VaultFailure(protectedFailureCode(result.reply))
    }
    fun renderFailed(uncertain: Boolean) {
        val snap = checkedSnapshot() ?: return
        if (snap.ticket == ticket && (snap.phase == RevealPhase.RENDERING || snap.phase == RevealPhase.CANCELLING)) {
            val step = if (uncertain) RevealStep.RENDER_UNCERTAIN else RevealStep.RENDER_FAILED
            apply(backend.step(ticket, step, nowMs()))
            dispatch()
        }
    }
    fun step(step: Int) = accept(backend.step(ticket, step, nowMs()))
    fun store(bytes: ByteArray) {
        try {
            if (closed) throw VaultFailure(VaultFailureCode.CANCELLED)
            accept(backend.store(ticket, bytes, nowMs()))
        } finally { bytes.fill(0) }
    }
    /** Reads the raw canonical account QR payload once from Rust so display packets stays outside the 1,536-byte cap. */
    fun readRaw(candidate: Any?): ByteArray {
        if (candidate !== engine || closed || displayConsumed) { cancel(ProtectedReason.USER); throw VaultFailure(VaultFailureCode.CANCELLED) }
        val res = readAndDispatch()
        rawConsumed = true
        return res.bytes
    }
    fun stageRendered(bytes: ByteArray) {
        if (!rawConsumed || (closed && !completed) || displayConsumed || renderedDisplay != null) { bytes.fill(0); throw VaultFailure(VaultFailureCode.CANCELLED) }
        renderedDisplay = bytes
    }
    fun cancel(reason: Int) { if (!closed) { apply(backend.cancel(ticket, reason, nowMs())); dispatch() } }
    fun read(candidate: Any?): Map<String, Any> {
        if (candidate !== engine || (closed && !completed) || displayConsumed || !current()) { cancel(ProtectedReason.USER); throw VaultFailure(VaultFailureCode.CANCELLED) }
        val staged = renderedDisplay
        if (staged != null) {
            displayConsumed = true
            renderedDisplay = null
            return mapOf("version" to 1, "id" to id, "display" to staged)
        }
        if (closed || rawConsumed) throw VaultFailure(VaultFailureCode.CANCELLED)
        val res = readAndDispatch()
        displayConsumed = true
        return mapOf("version" to 1, "id" to id, "display" to res.bytes)
    }
    private fun readAndDispatch(): RevealReadResult {
        val result = backend.read(ticket, nowMs())
        try {
            relay.observe(result.outcome, result.status)
            dispatch()
            if (relay.storageFault) throw VaultFailure(VaultFailureCode.STORAGE)
            if (result.status != VaultStatusCode.OK || result.outcome != ProtectedOutcome.COMPLETED ||
                result.bytes.isEmpty() || (closed && !completed)) {
                throw VaultFailure(if (result.outcome != 0) protectedFailureCode(result.outcome) else VaultFailureCode.CANCELLED)
            }
            return result
        } catch (failure: Throwable) {
            result.erase()
            throw failure
        }
    }
    override fun close() {
        displayConsumed = true
        renderedDisplay?.fill(0); renderedDisplay = null
        super.close()
    }
    override fun readSnapshot() = backend.snapshot(ticket)
    override fun ackTerminal(revision: Int) = backend.ack(ticket, revision, nowMs())
    override fun cancelForClose() = cancelAndRetire(
        { backend.cancel(ticket, ProtectedReason.USER, nowMs()) }, RevealPhase.TERMINAL,
    )
    override fun onAction(snap: ProtectedSnapshot) {
        if ((snap.action and RevealAction.SHOW) != 0 && snap.revision != lastShownRev) { lastShownRev = snap.revision; onShow() }
    }
}

/** Thin relay for Rust `vault_protected_switch_*`. */
internal class NativeSwitchRelay(
    ticket: Long, nowMs: () -> Long, apply: (LifecycleResult) -> Unit, onTerminal: (Int) -> Unit = {},
    private val backend: SwitchBackend = RustSwitchBackend, onClose: () -> Unit = {},
) : ProtectedRelay(ticket, nowMs, apply, SwitchFlag.RELEASE_PENDING, SwitchAction.RETIRE, onTerminal, onClose) {
    /** The credential child must share the ticket whose source binding Rust captured. */
    fun admitBound(target: Int, facts: Int, credentialTicket: Long): VaultFailureCode? {
        if (closed || ticket == 0L || ticket != credentialTicket) return VaultFailureCode.CANCELLED
        val result = begin(target, facts)
        return when {
            !result.releaseConfirmed() -> VaultFailureCode.STORAGE
            result.reply != ProtectedOutcome.NONE -> protectedFailureCode(result.reply)
            result.ticket != ticket || closed -> VaultFailureCode.CANCELLED
            else -> null
        }
    }

    private var retry: (() -> Unit)? = null
    private var due = false

    override fun isTerminal(snap: ProtectedSnapshot) =
        snap.phase == SwitchPhase.TERMINAL && snap.outcome != ProtectedOutcome.NONE

    override fun onAction(snap: ProtectedSnapshot) {
        if (retry != null && snap.phase == SwitchPhase.SETTLING && snap.action == SwitchAction.SETTLE &&
            snap.flags and SwitchFlag.RELEASE_PENDING == 0) due = true
    }

    override fun afterDispatch() {
        if (!due) return
        // Finish the wake revision's ACK before SETTLED can publish a new RETIRE.
        due = false
        val resume = retry
        retry = null
        resume?.invoke()
    }

    fun settleCommitted(lifecycleReply: Int, finish: (Boolean) -> Unit) {
        if (completed) {
            finish(lifecycleReply == LifecycleReply.SETTLED)
            return
        }
        val result = step(SwitchStep.SETTLED, SwitchStepStatus.OK)
        if (result.acceptedFor(ticket)) {
            val held = checkedSnapshot()
            if (held?.ticket == ticket && held.phase == SwitchPhase.SETTLING &&
                held.action == SwitchAction.SETTLE && held.retryDelayMs > 0 && result.wakeMs > 0) {
                retry = { settleCommitted(lifecycleReply, finish) }
                return
            }
        }
        finish(lifecycleReply == LifecycleReply.SETTLED && completed && result.status == VaultStatusCode.OK &&
            result.ticket == ticket && result.reply == ProtectedOutcome.COMPLETED)
    }

    fun bindCurrent(generation: ByteArray) {
        if (backend.bindCurrent(generation) != VaultStatusCode.OK) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    }

    fun begin(target: Int, facts: Int) = backend.begin(ticket, target, nowMs(), facts).also {
        apply(it)
        if (it.acceptedFor(ticket)) dispatch()
    }
    fun step(step: Int, status: Int) = backend.step(ticket, step, status, nowMs()).also { apply(it); dispatch() }
    fun cancel(reason: Int) = backend.cancel(ticket, reason, nowMs()).also { apply(it); dispatch() }
    override fun readSnapshot() = backend.snapshot(ticket)
    override fun ackTerminal(revision: Int) = backend.ack(ticket, revision, nowMs())
    override fun cancelForClose() = cancelAndRetire(
        { backend.cancel(ticket, ProtectedReason.USER, nowMs()) }, SwitchPhase.TERMINAL,
    )
}

internal fun LifecycleResult.acceptedFor(expected: Long) =
    expected != 0L && ticket == expected && status == VaultStatusCode.OK && reply == ProtectedOutcome.NONE

internal fun LifecycleResult.releaseConfirmed() = status == VaultStatusCode.OK &&
    reply != ProtectedOutcome.STORAGE && reply != ProtectedOutcome.CLEANUP_UNCERTAIN
