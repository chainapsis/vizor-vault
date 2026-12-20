package com.keplr.vizor.vault


internal data class NativePresentationWriteSnapshot(
    val ticket: Long,
    val action: Int,
    val revision: Int,
    val outcome: Int,
    val flags: Int = 0,
    val retryDelayMs: Long = 0L,
) {
    val releasePending: Boolean get() = flags and PresentationWriteFlag.RELEASE_PENDING != 0
    fun toSlot() = SlotSnapshot(ticket, action, revision, outcome, releasePending, retryDelayMs)

    companion object {
        fun decode(packet: ByteArray?): NativePresentationWriteSnapshot {
            val b = PresentationWriteSnapshotPacket.decode(packet) ?: throw IllegalStateException("presentation snapshot")
            return NativePresentationWriteSnapshot(
                ticket = b.ticket,
                action = b.action,
                revision = b.revision,
                outcome = b.outcome,
                flags = b.flags,
                retryDelayMs = b.retryDelayMs,
            )
        }
    }
}

internal interface NativePresentationWriteBackend {
    fun begin(ticket: Long, session: ByteArray, name: ByteArray, avatar: Int, nowMs: Long, facts: Int, clock: ByteArray): LifecycleResult
    fun snapshot(ticket: Long): NativePresentationWriteSnapshot
    fun work(ticket: Long): NativeSlotWork
    fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long): LifecycleResult
    fun step(ticket: Long, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
    fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
}

internal object RustPresentationWriteNative : NativePresentationWriteBackend {
    override fun begin(ticket: Long, session: ByteArray, name: ByteArray, avatar: Int, nowMs: Long, facts: Int, clock: ByteArray) =
        decodeSlotLifecycle(NativeBridge.presentationWriteBegin(ticket, session, name, avatar, nowMs, facts, clock))
    override fun snapshot(ticket: Long): NativePresentationWriteSnapshot {
        val p = NativeBridge.presentationWriteSnapshot(ticket)
        return try { NativePresentationWriteSnapshot.decode(p) } finally { p?.fill(0) }
    }
    override fun work(ticket: Long): NativeSlotWork =
        NativeSlotWork.decode(NativeBridge.presentationWriteWork(ticket))
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int, bytes: ByteArray, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.presentationWriteWorkDone(ticket, work, status, revision, bytes, nowMs))
    override fun step(ticket: Long, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.presentationWriteStep(ticket, nowMs))
    override fun cancel(ticket: Long, reason: Int, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.presentationWriteCancel(ticket, reason, nowMs))
    override fun ackAction(ticket: Long, revision: Int, nowMs: Long) =
        decodeSlotLifecycle(NativeBridge.presentationWriteAckAction(ticket, revision, nowMs))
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

internal var retirementResultBackend: (Int, Boolean) -> ByteArray? = { outcome, targetCurrent ->
    NativeBridge.retirementResult(outcome, if (targetCurrent) 1 else 0)
}

internal fun mapRustRetirementOutcome(outcome: Int, targetCurrent: Boolean): Int {
    val packet = retirementResultBackend(outcome, targetCurrent)
        ?: return RetirementOutcome.STORAGE
    try {
        val b = RetirementResultPacket.decode(packet) ?: return RetirementOutcome.STORAGE
        return if (b.status != VaultStatusCode.OK) RetirementOutcome.STORAGE else b.outcome
    } finally { packet.fill(0) }
}

/** Thin relay for Rust `vault_presentation_write_*`. Treats `CHANGED` (11) as durable success. */
internal class NativePresentationWriteOperation(
    workEffects: PrivateWorkEffects,
    effects: NativeCredentialEffects,
    private val backend: NativePresentationWriteBackend = RustPresentationWriteNative,
    private val onTerminal: (Int) -> Unit,
    onSettled: (NativePresentationWriteOperation) -> Unit = {},
) : NativeSlotOperation(
    workEffects, effects,
    PresentationWriteOutcome.NONE, PresentationWriteOutcome.STORAGE, PresentationWriteOutcome.CLEANUP_UNCERTAIN,
    { @Suppress("UNCHECKED_CAST") onSettled(it as NativePresentationWriteOperation) },
) {
    fun start(session: ByteArray, name: ByteArray, avatar: Int) {
        check(!started)
        val res = try {
            backend.begin(ticket, session, name, avatar, effects.now(), effects.facts(), effects.clock())
        } catch (_: Exception) { LifecycleResult.lost }
        finally { session.fill(0); name.fill(0) }
        handleBegin(res, PresentationWriteOutcome.INVALID_REQUEST, PresentationWriteOutcome.CANCELLED..PresentationWriteOutcome.CLEANUP_UNCERTAIN)
    }

    fun cancel(reason: Int) = startCancel(reason)

    override fun retire(reason: String) = startCancel(cancelReasonFor(reason))

    override fun cancelReasonFor(reason: String): Int = when (reason) {
        "lock" -> PresentationWriteReason.LOCK
        "background" -> PresentationWriteReason.BACKGROUND
        "expired" -> PresentationWriteReason.EXPIRED
        "detached" -> PresentationWriteReason.DETACHED
        "capture" -> PresentationWriteReason.CAPTURE
        else -> PresentationWriteReason.USER
    }

    override fun readSnapshot(): SlotSnapshot = backend.snapshot(ticket).toSlot()
    override fun ackTerminal(revision: Int) = backend.ackAction(ticket, revision, effects.now())
    override fun cancelCall(reason: Int) = backend.cancel(ticket, reason, effects.now())
    override fun isConfirmedOutcome(outcome: Int) =
        outcome != PresentationWriteOutcome.CLEANUP_UNCERTAIN && outcome != PresentationWriteOutcome.STORAGE
    override fun onFinish(outcome: Int) = onTerminal(outcome)

    override fun dispatchAction(snap: SlotSnapshot) {
        when (snap.action) {
            PresentationWriteAction.ROOT_READ, PresentationWriteAction.STEP -> runWorker({
                if (snap.action == PresentationWriteAction.STEP) backend.step(ticket, effects.now())
                else backend.work(ticket).use { w ->
                    if (w.work != PresentationWriteWork.ROOT_READ) {
                        backend.workDone(ticket, w.work, PresentationWriteWorkResult.FAILED, snap.revision, ByteArray(0), effects.now())
                    } else {
                        val root = runCatching { effects.readRoot(null) }.getOrNull()
                        if (root == null) backend.workDone(ticket, w.work, PresentationWriteWorkResult.FAILED, snap.revision, ByteArray(0), effects.now())
                        else try { backend.workDone(ticket, w.work, PresentationWriteWorkResult.OK, snap.revision, root, effects.now()) }
                        finally { root.fill(0) }
                    }
                }
            }) { res ->
                val queued = pendingCancelReason.also { pendingCancelReason = null }
                if (res.status != VaultStatusCode.OK && res.reply == PresentationWriteOutcome.NONE) dispatch()
                else {
                    effects.apply(res)
                    if (queued != null && !terminalDone) startCancel(queued) else dispatch()
                }
            }
            PresentationWriteAction.CANCEL -> startCancel(PresentationWriteReason.EXPIRED)
            else -> startCancel(PresentationWriteReason.USER)
        }
    }
}
