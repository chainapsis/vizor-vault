package com.keplr.vizor.vault

/** Rust owns classification, mailbox, selection and retirement for one unified flow. */
internal interface UnifiedFlowNative {
    fun event(event: Int, ticket: Long, facts: Int): LifecycleResult
    fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult
    /** Packed phase, kind and flags from the Rust unified snapshot. */
    fun state(ticket: Long): Int
    /** Packed unique and expected fragment counts from the Rust mailbox. */
    fun progress(ticket: Long): Long
    fun adoptAddress(ticket: Long): Int
    fun adoptRound(ticket: Long): ByteArray?
    fun consume(ticket: Long, revision: Int): Int
    fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult
    fun flowCodeNamed(name: String): Int
    fun selectedRead(ticket: Long, id: String, handle: String): String?
    fun selectedEvent(ticket: Long, event: ByteArray, handle: String, progress: Long): LifecycleResult
    fun notice(ticket: Long): String?
}

/** Per-Activity admission and direct native calls; lifecycle effects run through the driver. */
internal class LifecycleUnifiedFlowNative(
    private val driver: AndroidLifecycleDriver,
    private val admission: AndroidRustAdmission,
) : UnifiedFlowNative {
    override fun event(event: Int, ticket: Long, facts: Int): LifecycleResult =
        driver.event(event, ticket, facts)

    override fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult =
        driver.fragment(ticket, bytes)

    override fun state(ticket: Long): Int = NativeBridge.flowState(ticket)

    override fun progress(ticket: Long): Long = NativeBridge.flowProgress(ticket)

    override fun adoptAddress(ticket: Long): Int =
        admission.transition { NativeBridge.unifiedScanAdoptAddress(ticket) }

    override fun adoptRound(ticket: Long): ByteArray? =
        admission.transition { NativeBridge.unifiedScanAdoptRound(ticket) }

    override fun consume(ticket: Long, revision: Int): Int =
        NativeBridge.flowConsume(ticket, revision)

    override fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult =
        driver.unifiedReport(ticket, report, value, extra)

    override fun flowCodeNamed(name: String): Int = NativeBridge.flowCodeNamed(name)

    override fun selectedRead(ticket: Long, id: String, handle: String): String? =
        NativeBridge.flowSelectedRead(ticket, id, handle)

    override fun selectedEvent(
        ticket: Long,
        event: ByteArray,
        handle: String,
        progress: Long,
    ): LifecycleResult = driver.unifiedSelectedEvent(ticket, event, handle, progress)

    override fun notice(ticket: Long): String? = NativeBridge.flowNotice(ticket)
}
