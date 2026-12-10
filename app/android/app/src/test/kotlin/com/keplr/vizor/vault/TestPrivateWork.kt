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
    override fun end(ticket: Long) { if (!pending.remove(ticket) || failEnd) faulted = true }
    override fun fault() { faulted = true }
}

internal fun testSetupPrivateWork(): PrivateWorkRegistration =
    PrivateWorkEffects { TestPrivateWork() }.begin(RustPrivateWork.SETUP) {}!!
