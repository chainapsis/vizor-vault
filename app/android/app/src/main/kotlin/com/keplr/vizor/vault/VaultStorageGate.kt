package com.keplr.vizor.vault

/// Process-wide exclusion between prepared custody use and deliberate removal.
/// A lease stays live through native work and exact cleanup, including after
/// authentication or lifecycle cancellation. Uncertain cleanup is terminal.
internal class AndroidVaultStorageGate {
    private val lock = Any()
    private var users = 0
    private var removal: Removal? = null
    private var nativeOwner: Owner? = null
    private var fault = false
    private var observationGeneration = 0L
    val hasCleanupFault: Boolean get() = synchronized(lock) { fault }
    val removalPending: Boolean get() = synchronized(lock) { removal != null }
    val currentOwner: Owner? get() = synchronized(lock) { nativeOwner }
    val hasObservations: Boolean get() = synchronized(lock) { users != 0 }
    fun block() = synchronized(lock) { fault = true }
    // UI identity only. Unlike an observation ticket, this grants no access and
    // remains comparable when a real cleanup fault must show a public failure.
    fun presentationGeneration(): Long = synchronized(lock) { observationGeneration }
    fun observationTicket(): Long? = synchronized(lock) {
        if (fault || removal != null || nativeOwner != null) null else observationGeneration
    }
    fun isObservationCurrent(ticket: Long): Boolean = synchronized(lock) {
        !fault && removal == null && nativeOwner == null && observationGeneration == ticket
    }
    fun hasForeignOwner(owner: Owner?): Boolean = synchronized(lock) { nativeOwner != null && nativeOwner !== owner }

    fun reserveOwner(): Owner = synchronized(lock) {
        requireAvailable()
        if (removal != null || nativeOwner != null || users != 0) throw VaultFailure(VaultFailureCode.BUSY)
        observationGeneration++
        Owner().also { nativeOwner = it }
    }

    /// Public metadata inspection has no authority to access protected custody.
    fun acquireObservation(): Use = synchronized(lock) {
        requireAvailable()
        if (removal != null || nativeOwner != null) throw VaultFailure(VaultFailureCode.BUSY)
        users++
        Use(null)
    }

    fun reserveRemoval(): Removal = synchronized(lock) {
        requireAvailable()
        if (removal != null || nativeOwner != null || users != 0) throw VaultFailure(VaultFailureCode.BUSY)
        observationGeneration++
        Removal().also { removal = it }
    }

    private fun requireAvailable() {
        if (fault) throw VaultFailure(VaultFailureCode.STORAGE)
    }

    inner class Use internal constructor(private val owner: Owner?) : AutoCloseable {
        private var closed = false
        fun block() = synchronized(lock) { if (!closed) fault = true }
        override fun close() {
            val drained = synchronized(lock) {
                if (closed) null else {
                    closed = true
                    if (owner == null) { users--; null } else owner.releaseChild()
                }
            }
            drained?.invoke()
        }
    }

    /// One root UI/native session; its protected store work may acquire nested
    /// uses. Only exact native cleanup and hidden acknowledgement release it.
    inner class Owner internal constructor() : AutoCloseable {
        // Main-thread correlation for the same root across scan adoption.
        internal var privateWork: PrivateWorkRegistration? = null
        private var children = 0
        private var closeRequested = false
        private var drained: Boolean? = null
        private var drainCallback: ((Boolean) -> Unit)? = null
        val isCurrent: Boolean get() = synchronized(lock) { nativeOwner === this && !closeRequested && !fault }
        fun acquireUse(): Use = synchronized(lock) {
            requireAvailable()
            if (removal != null) throw VaultFailure(VaultFailureCode.BUSY)
            if (nativeOwner !== this || closeRequested) throw VaultFailure(VaultFailureCode.CANCELLED)
            children++
            Use(this)
        }
        fun block() = synchronized(lock) { if (nativeOwner === this) fault = true }
        /// Unknown native cleanup poisons this exact owner before requesting a
        /// draining close; a destroyed Activity cannot release a replacement.
        fun abandon() {
            val completion = synchronized(lock) {
                if (nativeOwner === this) { fault = true; closeRequested = true; releaseIfDrained() } else null
            }
            completion?.invoke()
        }
        override fun close() {
            val completion = synchronized(lock) {
                if (nativeOwner === this) { closeRequested = true; releaseIfDrained() } else null
            }
            completion?.invoke()
        }
        /** One exact terminal resource receipt; never called under the storage lock. */
        fun whenDrained(completion: (Boolean) -> Unit) {
            val deliver: (() -> Unit)? = synchronized(lock) {
                val result = drained
                if (result != null) ({ completion(result) }) else {
                    check(drainCallback == null)
                    drainCallback = completion
                    null
                }
            }
            deliver?.invoke()
        }
        internal fun releaseChild(): (() -> Unit)? {
            check(children > 0); children--
            return releaseIfDrained()
        }
        private fun releaseIfDrained(): (() -> Unit)? {
            if (!closeRequested || children != 0 || nativeOwner !== this) return null
            nativeOwner = null
            val result = !fault
            drained = result
            val completion = drainCallback
            drainCallback = null
            return completion?.let { { it(result) } }
        }
    }

    inner class Removal internal constructor() : AutoCloseable {
        private var running = false
        private var consumed = false
        private var closeRequested = false
        fun belongsTo(gate: AndroidVaultStorageGate): Boolean = this@AndroidVaultStorageGate === gate
        fun requireCurrent() = synchronized(lock) {
            requireAvailable()
            if (removal !== this) throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        fun requireUncommitted() = synchronized(lock) {
            requireCurrent()
            if (consumed || closeRequested) throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        fun <T> commit(body: () -> T): T {
            synchronized(lock) {
                requireCurrent()
                if (consumed || closeRequested) throw VaultFailure(VaultFailureCode.CANCELLED)
                consumed = true
                running = true
            }
            try { return body() }
            catch (failure: Throwable) { block(); throw failure }
            finally { synchronized(lock) {
                running = false
                if (closeRequested && removal === this) removal = null
            } }
        }
        fun block() = synchronized(lock) { if (removal === this) fault = true }
        override fun close() = synchronized(lock) {
            closeRequested = true
            if (!running && removal === this) removal = null
        }
    }

    companion object {
        val process = AndroidVaultStorageGate()
    }
}

/// Rust keeps the process registry of admitted private work and its sticky
/// cleanup-fault latch. Owners report into it and read the fault back.
internal interface PrivateWork {
    /// A nonzero ticket, or null while a fault is latched or the registry is full.
    fun begin(): Long?
    fun phase(ticket: Long, phase: PrivateWorkPhase): Boolean
    fun retirement(ticket: Long): PrivateWorkRetirement
    fun retained(ticket: Long, facts: Int): Boolean
    fun end(ticket: Long)
    fun fault()
    val faulted: Boolean
}

internal enum class PrivateWorkPhase(val raw: Int) { PRIVATE(1), RETAINED(2), SIGNING_DISPLAY(3) }
internal enum class PrivateWorkRetirement { LIVE, INACTIVE, BACKGROUND, LOCK, UNKNOWN }

/// A bridge failure reads as faulted; the same library serves every call.
internal class RustPrivateWork(private val kind: Int) : PrivateWork {
    override fun begin() = runCatching { NativeBridge.workBegin(kind) }.getOrDefault(0L).takeIf { it != 0L }
    override fun phase(ticket: Long, phase: PrivateWorkPhase): Boolean =
        runCatching { NativeBridge.workPhase(ticket, phase.raw) == 0 }.getOrDefault(false)
    override fun retirement(ticket: Long): PrivateWorkRetirement =
        when (runCatching { NativeBridge.workRetirement(ticket) }.getOrDefault(-1)) {
            0 -> PrivateWorkRetirement.LIVE
            1 -> PrivateWorkRetirement.INACTIVE
            2 -> PrivateWorkRetirement.BACKGROUND
            3 -> PrivateWorkRetirement.LOCK
            else -> PrivateWorkRetirement.UNKNOWN.also { fault() }
        }
    override fun retained(ticket: Long, facts: Int) = runCatching { NativeBridge.workRetained(ticket, facts) == 1 }.getOrDefault(false)
    override fun end(ticket: Long) {
        if (runCatching { NativeBridge.workEnd(ticket) }.getOrNull() != 0) fault()
    }
    override fun fault() { runCatching { NativeBridge.workFault(kind) } }
    override val faulted get() = runCatching { NativeBridge.workFaults() != 0 }.getOrDefault(true)

    companion object {
        const val ADDRESS_SCAN = 1
        const val SECRET_REVEAL = 2
        const val SIGNING_ROUND = 3
        const val UNIFIED_SCAN = 4
        const val CREDENTIAL = 5
        const val SETUP = 6
    }
}

/**
 * Routes Rust's exact-ticket retirement facts to the resource owner. Membership is
 * neither custody admission nor proof that a camera, worker or callback drained.
 * Like its owning coordinators, this routing table is confined to the main thread.
 */
internal class PrivateWorkEffects(private val makeWork: (Int) -> PrivateWork) {
    private val owners = linkedSetOf<PrivateWorkRegistration>()
    val hasWork: Boolean get() = owners.isNotEmpty()
    val hasLiveWork: Boolean get() = owners.any { it.live }
    fun ownsRoot(root: AndroidVaultStorageGate.Owner): Boolean = root.privateWork in owners

    fun begin(kind: Int, retire: (PrivateWorkRetirement) -> Unit): PrivateWorkRegistration? {
        val work = makeWork(kind)
        val ticket = work.begin() ?: return null
        return PrivateWorkRegistration(kind, work, ticket, retire) { owners.remove(it) }
            .also { owners.add(it) }
    }

    fun bind(kind: Int, root: AndroidVaultStorageGate.Owner,
        dispatch: (() -> Unit) -> Unit, protect: () -> Unit,
        retire: (PrivateWorkRetirement) -> Unit): PrivateWorkRegistration? {
        if (root.privateWork != null) return null
        val registration = begin(kind, retire) ?: return null
        root.privateWork = registration
        root.whenDrained { clean -> dispatch {
            if (!registration.end(confirmed = clean)) protect()
        } }
        return registration
    }

    fun applyRetirements() {
        // The callback can end itself or another exact owner.
        owners.toList().forEach { it.applyRetirement() }
    }

    /** Joins exact owner receipts; membership or a Rust pending mask is no drain receipt. */
    fun applyRetirementsAndJoin(completion: (Boolean) -> Unit): () -> Unit {
        val snapshot = owners.toList()
        if (snapshot.isEmpty()) { completion(true); return {} }
        var remaining = snapshot.size
        var confirmed = true
        var replied = false
        snapshot.forEach { owner -> owner.whenEnded { clean ->
            if (replied) return@whenEnded
            confirmed = confirmed && clean
            remaining--
            if (remaining == 0) { replied = true; completion(confirmed) }
        } }
        snapshot.forEach { it.applyRetirement() }
        // Deadline failure is not a cleanup receipt: retain each exact debt.
        return {
            if (!replied) {
                replied = true
                snapshot.forEach { it.faultIfPending() }
                completion(false)
            }
        }
    }
}

internal class PrivateWorkRegistration(
    val kind: Int,
    private val work: PrivateWork,
    val ticket: Long,
    retire: (PrivateWorkRetirement) -> Unit,
    private val detach: (PrivateWorkRegistration) -> Unit,
) {
    private var retire: ((PrivateWorkRetirement) -> Unit)? = retire
    private var retirementApplied = false
    private var ended = false
    private var cleanupConfirmed = false
    private val endWaiters = mutableListOf<(Boolean) -> Unit>()
    val faulted: Boolean get() = work.faulted
    val live: Boolean get() = !ended && work.retirement(ticket) == PrivateWorkRetirement.LIVE
    /** Rust decides whether this exact work may keep its display. */
    fun retained(closing: Boolean, rootLost: Boolean): Boolean =
        !ended && work.retained(ticket, (if (closing) 1 else 0) or (if (rootLost) 2 else 0))

    fun phase(phase: PrivateWorkPhase): Boolean {
        if (ended || retirementApplied) return false
        if (work.phase(ticket, phase)) return true
        val reason = work.retirement(ticket)
        dispatch(if (reason == PrivateWorkRetirement.LIVE) PrivateWorkRetirement.UNKNOWN else reason)
        return false
    }

    /** Transfer only the exact admitted owner, before its retirement was applied. */
    fun transfer(retire: (PrivateWorkRetirement) -> Unit): Boolean {
        if (ended || retirementApplied || !live) return false
        this.retire = retire
        return true
    }

    fun applyRetirement() {
        if (ended || retirementApplied) return
        val reason = work.retirement(ticket)
        if (reason == PrivateWorkRetirement.LIVE) return
        dispatch(reason)
    }

    private fun dispatch(reason: PrivateWorkRetirement) {
        retirementApplied = true
        if (reason == PrivateWorkRetirement.UNKNOWN) work.fault()
        try { retire?.invoke(reason) } catch (_: Exception) { work.fault() }
    }

    fun fault() = work.fault()
    fun faultIfPending() { if (!ended) work.fault() }
    fun whenEnded(completion: (Boolean) -> Unit) {
        if (ended) completion(cleanupConfirmed) else endWaiters.add(completion)
    }

    /** Invoke only after this owner's payload, authorization and resources settled. */
    fun end(confirmed: Boolean): Boolean {
        if (ended) return cleanupConfirmed
        ended = true
        if (!confirmed) work.fault()
        retire = null
        detach(this)
        work.end(ticket)
        cleanupConfirmed = confirmed && !work.faulted
        val waiters = endWaiters.toList(); endWaiters.clear()
        waiters.forEach { runCatching { it(cleanupConfirmed) } }
        return cleanupConfirmed
    }
}
