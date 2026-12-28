package com.keplr.vizor.vault

/// Per-test stand-in for the Rust registry, whose latch is process-sticky.
internal class TestPrivateWork : PrivateWork {
    private var last = 0L
    val pending = mutableSetOf<Long>()
    val phases = mutableMapOf<Long, PrivateWorkPhase>()
    val retirements = mutableMapOf<Long, PrivateWorkRetirement>()
    var failEnd = false
    var refuseBegin = false
    var failPhase = false
    override var faulted = false
        private set
    override fun begin(): Long? = if (faulted || refuseBegin) null else (++last).also { pending.add(it) }
    override fun phase(ticket: Long, phase: PrivateWorkPhase): Boolean {
        if (failPhase || ticket !in pending || retirement(ticket) != PrivateWorkRetirement.LIVE) return false
        phases[ticket] = phase
        return true
    }
    override fun retirement(ticket: Long) =
        if (ticket in pending) retirements[ticket] ?: PrivateWorkRetirement.LIVE else PrivateWorkRetirement.UNKNOWN
    override fun retained(ticket: Long, facts: Int) = facts == 0 && !faulted && retirement(ticket) == PrivateWorkRetirement.LIVE
    override fun end(ticket: Long) { if (!pending.remove(ticket) || failEnd) faulted = true }
    override fun fault() { faulted = true }
}

internal fun testSetupPrivateWork(): PrivateWorkRegistration =
    PrivateWorkEffects { TestPrivateWork() }.begin(PrivateWorkCode.SETUP) {}!!

/** Explicit scripted Rust facts for Activity fixtures that never load JNI. */
internal class TestActivityPrivateWork(private val activity: MainActivity) {
    private val works = mutableListOf<Pair<Int, TestPrivateWork>>()
    val effects: PrivateWorkEffects get() = MainActivity::class.java.getDeclaredField("privateWorkEffects")
        .apply { isAccessible = true }.get(activity) as PrivateWorkEffects
    init {
        activity.privateWorkFactory = { kind -> TestPrivateWork().also { works.add(kind to it) } }
        val rust = activity.sessionSelection.driver as TestSessionDriver
        rust.onFence = { retire(PrivateWorkRetirement.LOCK) }
        rust.live = { works.any { (_, work) -> work.pending.any { work.retirement(it) == PrivateWorkRetirement.LIVE } } }
    }
    fun retire(reason: PrivateWorkRetirement) {
        works.forEach { (kind, work) -> work.pending.toList().forEach { ticket ->
            val phase = work.phases[ticket] ?: if (kind in 3..5) PrivateWorkPhase.RETAINED else PrivateWorkPhase.PRIVATE
            if (work.retirement(ticket) == PrivateWorkRetirement.LIVE &&
                (reason != PrivateWorkRetirement.INACTIVE || phase == PrivateWorkPhase.PRIVATE)) {
                work.retirements[ticket] = reason
            }
        } }
    }
    fun bind(kind: Int, root: AndroidVaultStorageGate.Owner,
        retire: (PrivateWorkRetirement) -> Unit): PrivateWorkRegistration =
        checkNotNull(effects.bind(kind, root, { it() }, { error("Unexpected native cleanup fault") }, retire))
}
