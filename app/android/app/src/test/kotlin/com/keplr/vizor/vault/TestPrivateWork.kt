package com.keplr.vizor.vault

/// Per-test stand-in for the Rust registry, whose latch is process-sticky.
internal class TestPrivateWork : PrivateWork {
    private var last = 0L
    val pending = mutableSetOf<Long>()
    var failEnd = false
    override var faulted = false
        private set
    override fun begin(): Long? = if (faulted) null else (++last).also { pending.add(it) }
    override fun end(ticket: Long) { if (!pending.remove(ticket) || failEnd) faulted = true }
    override fun fault() { faulted = true }
}
