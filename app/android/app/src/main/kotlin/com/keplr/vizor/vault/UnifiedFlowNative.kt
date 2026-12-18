package com.keplr.vizor.vault

import java.nio.ByteBuffer

/** Read-only unified scan snapshot returned by Rust. */
internal data class UnifiedFlowSnapshot(
    val status: Int,
    val kind: Int,
    val phase: Int,
    val revision: Int,
    val uniqueFragments: Int,
    val expectedFragments: Int,
    val guidance: Int,
    val detectedNetwork: Int,
    val refusal: Int,
    val flags: Int,
) {
    companion object {
        private val lost = UnifiedFlowSnapshot(
            status = VaultStatusCode.INTERNAL,
            kind = FlowKind.NONE,
            phase = UnifiedPhase.CLOSED,
            revision = 0,
            uniqueFragments = 0,
            expectedFragments = 0,
            guidance = FlowCode.NONE,
            detectedNetwork = 0,
            refusal = VaultStatusCode.INTERNAL,
            flags = FlowFlag.MAILBOX_FAULT,
        )

        /** Rust packs the ten u32 fields big-endian. A lost packet fails closed. */
        fun decode(packet: ByteArray?): UnifiedFlowSnapshot {
            if (packet == null || packet.size != 40) return lost
            val fields = ByteBuffer.wrap(packet)
            return UnifiedFlowSnapshot(
                fields.int, fields.int, fields.int, fields.int, fields.int,
                fields.int, fields.int, fields.int, fields.int, fields.int,
            )
        }
    }
}

/** Rust owns classification, mailbox, selection and retirement for one unified flow. */
internal interface UnifiedFlowNative {
    fun event(event: Int, ticket: Long, facts: Int): LifecycleResult
    fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult
    fun snapshot(ticket: Long): UnifiedFlowSnapshot
    fun adoptAddress(ticket: Long): Int
    fun adoptRound(ticket: Long): ByteArray?
    fun consume(ticket: Long, revision: Int): Int
    fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult
}

/** Android lifecycle entry point; effects run through the driver's hosts. */
internal class LifecycleUnifiedFlowNative(
    private val driver: AndroidLifecycleDriver,
    private val admission: AndroidRustAdmission,
) : UnifiedFlowNative {
    override fun event(event: Int, ticket: Long, facts: Int): LifecycleResult =
        driver.event(event, ticket, facts)

    override fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult =
        driver.fragment(ticket, bytes)

    override fun snapshot(ticket: Long): UnifiedFlowSnapshot =
        UnifiedFlowSnapshot.decode(NativeBridge.unifiedFlowSnapshot(ticket))

    override fun adoptAddress(ticket: Long): Int =
        admission.transition { NativeBridge.unifiedScanAdoptAddress(ticket) }

    override fun adoptRound(ticket: Long): ByteArray? =
        admission.transition { NativeBridge.unifiedScanAdoptRound(ticket) }

    override fun consume(ticket: Long, revision: Int): Int =
        NativeBridge.flowConsume(ticket, revision)

    override fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult =
        driver.unifiedReport(ticket, report, value, extra)
}
