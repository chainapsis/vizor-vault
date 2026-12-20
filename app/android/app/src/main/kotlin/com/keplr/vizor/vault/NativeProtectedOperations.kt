package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class ProtectedSnapshot(
    val ticket: Long, val kind: Int, val phase: Int, val action: Int, val revision: Int,
    val outcome: Int, val flags: Int, val deadlineMs: Long, val retryDelayMs: Long,
) {
    companion object {
        fun decode(packet: ByteArray?) = ProtectedSnapshotPacket.decode(packet)?.let {
            ProtectedSnapshot(it.ticket, it.intent, it.phase, it.action, it.revision, it.outcome, it.flags, it.deadlineMs, it.retryDelayMs)
        } ?: throw VaultFailure(VaultFailureCode.NATIVE)
    }
}

internal data class RevealReadResult(val status: Int, val outcome: Int, val revision: Int, val bytes: ByteArray) {
    fun erase() = bytes.fill(0)
    companion object {
        fun decode(packet: ByteArray?): RevealReadResult {
            val p = packet ?: throw VaultFailure(VaultFailureCode.NATIVE)
            try {
                if (p.size < 12) throw VaultFailure(VaultFailureCode.NATIVE)
                val b = ByteBuffer.wrap(p).order(ByteOrder.BIG_ENDIAN)
                val s = b.int; val o = b.int; val r = b.int
                return RevealReadResult(s, o, r, ByteArray(b.remaining()).also(b::get))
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
    fun begin(ticket: Long, target: Int, nowMs: Long, facts: Int): LifecycleResult
    fun snapshot(ticket: Long): ProtectedSnapshot
    fun step(ticket: Long, step: Int, status: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun ack(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
}

internal object RustSwitchBackend : SwitchBackend {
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
    protected val apply: (LifecycleResult) -> Unit,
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
    private var dispatching = false
    private var recheck = false
    private var terminalRevision: Int? = null
    private var lastActionRevision: Int? = null
    protected abstract fun readSnapshot(): ProtectedSnapshot
    protected abstract fun ackTerminal(revision: Int): LifecycleResult
    protected abstract fun cancelRemote(reason: Int): LifecycleResult
    protected open fun onAction(snap: ProtectedSnapshot) = Unit

    fun nativeChanged() = dispatch()
    protected fun dispatch() {
        if (closed) return
        if (dispatching) { recheck = true; return }
        dispatching = true
        try {
            do {
                recheck = false
                val snap = runCatching(::readSnapshot).getOrNull() ?: return
                if (snap.ticket != ticket || snap.retryDelayMs > 0L) return
                onAction(snap)
                val retiring = snap.action == retireAction
                if (retiring && (snap.flags and releasePendingFlag) != 0) return
                if (snap.outcome != ProtectedOutcome.NONE && (snap.flags and releasePendingFlag) == 0) {
                    if (terminalRevision == null || (retiring && terminalRevision != snap.revision)) {
                        terminalRevision = snap.revision
                        val ack = ackTerminal(snap.revision)
                        apply(ack)
                        if (BuildConfig.BUILD_TYPE == "e2e" && snap.outcome == ProtectedOutcome.COMPLETED &&
                            ack.status == VaultStatusCode.OK &&
                            ack.dirtyOwners and (if (this is NativeRevealRelay) DirtyOwner.REVEAL else DirtyOwner.SWITCH) == 0) {
                            observedAck?.invoke(this is NativeRevealRelay)
                        }
                        if (recheck) continue
                    }
                    completed = snap.outcome == ProtectedOutcome.COMPLETED
                    closed = true
                    onTerminal(snap.outcome)
                } else if (!closed && snap.action != 0 && snap.revision != lastActionRevision) {
                    lastActionRevision = snap.revision
                    apply(ackTerminal(snap.revision))
                }
            } while (recheck && !closed)
        } finally { dispatching = false }
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching { apply(cancelRemote(ProtectedReason.USER)) }
        runCatching { onClose() }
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
    fun begin(intent: Int, facts: Int) { apply(backend.begin(ticket, intent, nowMs(), facts)); dispatch() }
    fun step(step: Int) { apply(backend.step(ticket, step, nowMs())); dispatch() }
    fun store(bytes: ByteArray) { try { apply(backend.store(ticket, bytes, nowMs())) } finally { bytes.fill(0) }; dispatch() }
    /** Reads the raw canonical account QR payload once from Rust so display JSON stays outside the 1,536-byte cap. */
    fun readRaw(candidate: Any?): ByteArray {
        if (candidate !== engine || closed) { cancel(ProtectedReason.USER); throw VaultFailure(VaultFailureCode.CANCELLED) }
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
            dispatch()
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
    override fun cancelRemote(reason: Int) = backend.cancel(ticket, reason, nowMs())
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
        if (closed || ticket != credentialTicket) return VaultFailureCode.CANCELLED
        val result = begin(target, facts)
        return when {
            result.status != VaultStatusCode.OK -> VaultFailureCode.STORAGE
            result.reply != ProtectedOutcome.NONE -> protectedFailureCode(result.reply)
            result.ticket != ticket || closed -> VaultFailureCode.CANCELLED
            else -> null
        }
    }

    fun advance(step: Int): Boolean {
        val result = this.step(step, SwitchStepStatus.OK)
        return result.status == VaultStatusCode.OK && result.ticket == ticket &&
            (result.reply == ProtectedOutcome.NONE || result.reply == ProtectedOutcome.COMPLETED)
    }

    fun begin(target: Int, facts: Int) = backend.begin(ticket, target, nowMs(), facts).also { apply(it); dispatch() }
    fun step(step: Int, status: Int) = backend.step(ticket, step, status, nowMs()).also { apply(it); dispatch() }
    fun cancel(reason: Int) = backend.cancel(ticket, reason, nowMs()).also { apply(it); dispatch() }
    override fun readSnapshot() = backend.snapshot(ticket)
    override fun ackTerminal(revision: Int) = backend.ack(ticket, revision, nowMs())
    override fun cancelRemote(reason: Int) = backend.cancel(ticket, reason, nowMs())
}
