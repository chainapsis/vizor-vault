package com.keplr.vizor.vault

import android.os.SystemClock
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicReference

internal object SessionCommand {
    const val LOCK_CLAIM = 2; const val LOCK_STEP = 3
    const val LOCK_ABANDON = 4; const val LOCK_FAILED = 5; const val CLOSE_REQUEST = 6
    const val CLOSE_STEP = 7; const val STATE = 8; const val ADMISSION_BEGIN = 9
    const val ADMISSION_END = 10; const val CLEANUP_FAILED = 11; const val LOCK_RECEIPT = 12
    const val LOCK_PENDING = 1; const val LOCK_IN_FLIGHT = 2; const val LOCK_FAILURE = 4
    const val CLOSE_PENDING = 8; const val SWITCH_PENDING = 16; const val CLEANUP_FAULT = 32
}

/** What native is about to do. [checksExpiry] lets an expired return fence first. */
internal enum class Admit(val raw: Int, val checksExpiry: Boolean = true) {
    START(1), READ(2, false), CLOSE(3), RESUME(4), CAMERA(5, false), OWNED(6)
}

/** The facts only native can see. Rust owns every other admission input. */
internal object AdmissionFact {
    const val FOREGROUND = 1; const val CLEANUP_FAULT = 2; const val ROOT = 4
    const val OPERATION = 8; const val CAMERA_OWNER = 16; const val PRESENTATION = 32
}

internal data class SessionTransitionResult(
    val status: Int, val flags: Int, val ticket: Long = 0, val revision: Long = 0,
    val generation: Long = 0, val walletEpoch: Long = 0, val changed: Boolean = false,
) {
    val lockPending get() = flags and SessionCommand.LOCK_PENDING != 0
    val closePending get() = flags and SessionCommand.CLOSE_PENDING != 0
    val faulted get() = flags and SessionCommand.CLEANUP_FAULT != 0
    companion object {
        fun unavailable() = SessionTransitionResult(9, SessionCommand.LOCK_PENDING or SessionCommand.CLEANUP_FAULT)
        fun decode(packet: ByteArray?): SessionTransitionResult? {
            if (packet?.size != 48) return null
            val bytes = ByteBuffer.wrap(packet)
            val status = bytes.int; val flags = bytes.int; val ticket = bytes.long
            val revision = bytes.long; val generation = bytes.long; val epoch = bytes.long
            val changed = bytes.int; val reserved = bytes.int
            if (status !in sessionTransitionStatuses ||
                flags and 63.inv() != 0 || ticket < 0 || changed !in 0..1 || reserved != 0) return null
            return SessionTransitionResult(status, flags, ticket, revision, generation, epoch, changed == 1)
        }
    }
}

internal fun interface SessionTransitionDriver {
    fun call(command: Int, nowMs: Long, ticket: Long): SessionTransitionResult
    fun admission(purpose: Int, facts: Int): Int = NativeBridge.admission(purpose, facts)
}

internal object RustSessionTransitionDriver : SessionTransitionDriver {
    override fun call(command: Int, nowMs: Long, ticket: Long): SessionTransitionResult {
        val result = runCatching { SessionTransitionResult.decode(NativeBridge.sessionTransition(command, nowMs, ticket)) }.getOrNull()
        val needsGrant = command in setOf(SessionCommand.LOCK_CLAIM, SessionCommand.CLOSE_REQUEST, SessionCommand.ADMISSION_BEGIN)
        val exactReply = command in setOf(SessionCommand.LOCK_STEP, SessionCommand.CLOSE_STEP, SessionCommand.LOCK_RECEIPT)
        if (result != null && !(result.status == 0 &&
                ((needsGrant && result.ticket <= 0) || (exactReply && result.ticket != ticket)))) return result
        if (command != SessionCommand.CLEANUP_FAILED) runCatching {
            NativeBridge.sessionTransition(SessionCommand.CLEANUP_FAILED, nowMs, 0)
        }
        return SessionTransitionResult.unavailable()
    }
}

/** No selection state is retained here. Rust owns every fence, executor and receipt. */
internal class SessionSelection(
    internal val driver: SessionTransitionDriver = RustSessionTransitionDriver,
    private val clock: () -> Long = SystemClock::elapsedRealtime,
    internal val pause: (Long) -> Unit = Thread::sleep,
    private val beforeAdmission: () -> Boolean = AndroidAutoLock::checkBeforeAdmission,
) {
    data class Lease(val id: Long)
    // The admitted user Lock that owns retry policy. It survives Activity
    // recreation and never grants admission or attests a drain.
    private val explicitRetry = AtomicReference<Any?>(null)
    fun requiresExplicitLockRetry(): Boolean {
        val request = explicitRetry.get() ?: return false
        if (!isDraining()) explicitRetry.compareAndSet(request, null)
        return explicitRetry.get() != null
    }
    fun now() = clock()
    fun command(command: Int, ticket: Long = 0): SessionTransitionResult =
        runCatching { driver.call(command, now(), ticket) }.getOrDefault(SessionTransitionResult.unavailable())
    fun state() = command(SessionCommand.STATE)
    fun isDraining() = state().lockPending
    /** Rust fenced for a new lifecycle Lock, so an earlier user Lock has drained.
     * A user Lock already claimed on this fence keeps its own retry policy. */
    fun lifecycleLockRequested() {
        val request = explicitRetry.get() ?: return
        if (needsLockExecutor()) explicitRetry.compareAndSet(request, null)
    }
    /** A fence no Lock has claimed yet, so any earlier Lock has settled in Rust. */
    fun needsLockExecutor() = state().flags and (SessionCommand.LOCK_PENDING or
        SessionCommand.LOCK_IN_FLIGHT or SessionCommand.LOCK_FAILURE) == SessionCommand.LOCK_PENDING
    fun beginExplicit(joining: Lease? = null): Lease? {
        val lease = joining ?: begin() ?: return null
        explicitRetry.set(Any())
        return lease
    }
    fun begin(): Lease? {
        val result = command(SessionCommand.LOCK_CLAIM)
        if (result.status == VaultStatusCode.PENDING) return null
        if (result.status != 0 || result.ticket <= 0) throw VaultFailure(VaultFailureCode.STORAGE)
        return Lease(result.ticket)
    }
    // Enqueue a terminal reply before a later step can overtake its publication.
    @Synchronized fun step(lease: Lease, terminal: (SessionTransitionResult) -> Unit = {}) =
        command(SessionCommand.LOCK_STEP, lease.id).also { if (it.status != VaultStatusCode.PENDING) terminal(it) }
    fun current(lease: Lease) = command(SessionCommand.LOCK_RECEIPT, lease.id).status == 0
    fun abandon(lease: Lease) = command(SessionCommand.LOCK_ABANDON, lease.id).status == 0
    fun failed(lease: Lease) = command(SessionCommand.LOCK_FAILED, lease.id).status == 0

    /** A process-owned attempt outlives the last Activity and its executor. */
    fun drainWithoutHost() {
        if (!isDraining() || requiresExplicitLockRetry()) return
        val lease = runCatching { begin() }.getOrNull() ?: return
        try {
            var result = step(lease)
            while (result.status == VaultStatusCode.PENDING) {
                pause(10)
                result = step(lease)
            }
            if (result.status !in lockTerminalStatuses) failed(lease)
        } catch (_: Exception) {
            failed(lease)
        }
    }

    /** Rust's one admission decision; null admits. A bridge failure reads as storage. */
    fun refusal(purpose: Admit, facts: Int): VaultFailureCode? {
        val current = if (purpose.checksExpiry && !beforeAdmission()) facts and AdmissionFact.FOREGROUND.inv() else facts
        return when (runCatching { driver.admission(purpose.raw, current) }.getOrNull()) {
            0 -> null
            2 -> VaultFailureCode.INACTIVE
            3 -> VaultFailureCode.BUSY
            else -> VaultFailureCode.STORAGE
        }
    }

    /** Acquiring a native storage use is atomic with Lock admission through a
     * bounded Rust permit. No native mutex or OS call runs under a Rust guard. */
    fun <T> admit(body: () -> T, rejected: (T) -> Unit): T {
        if (!beforeAdmission()) throw VaultFailure(VaultFailureCode.INACTIVE)
        val permit = command(SessionCommand.ADMISSION_BEGIN)
        if (permit.status != 0 || permit.ticket <= 0) throw VaultFailure(
            if (permit.status == VaultStatusCode.PENDING) VaultFailureCode.BUSY else VaultFailureCode.STORAGE)
        var ended = false
        try {
            val value = body()
            ended = true
            if (command(SessionCommand.ADMISSION_END, permit.ticket).status != 0) {
                rejected(value)
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            return value
        } finally {
            if (!ended) command(SessionCommand.ADMISSION_END, permit.ticket)
        }
    }
}

internal object AndroidSessionSelection { val process = SessionSelection() }
