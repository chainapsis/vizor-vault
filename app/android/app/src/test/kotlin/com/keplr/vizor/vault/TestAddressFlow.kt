package com.keplr.vizor.vault

import java.nio.ByteBuffer

/**
 * Stands in for the Rust address flow on the JVM, which cannot load JNI. It
 * answers the healthy path and lets a test choose one refusal. The order itself
 * is tested in crates/vault-mobile/src/viewing_api/address_flow/tests.rs.
 */
internal class TestAddressFlow(private val work: PrivateWork = TestPrivateWork()) : AddressFlowNative {
    lateinit var scans: AndroidVaultAddressScan
    var phase = 0
    var refusal = 0
    var startStatus = 0
    var packet: ByteArray? = addressVerificationPacket()
    var verifications = 0
    var duringVerify: () -> Unit = {}
    val events = mutableListOf<Pair<Int, Int>>()
    private var covered = false
    private var worker = false
    private var retired = false
    private var hidden = false

    fun adopt() { phase = FlowPhase.CANDIDATE; refusal = 0; covered = false; worker = false; retired = false; hidden = false }

    private fun emit(status: Int, vararg effects: Int): LifecycleResult {
        effects.forEach { scans.effect(it) }
        return LifecycleResult(effects.fold(0, Int::or), status = status)
    }
    private fun close(reason: Int, cover: Boolean): LifecycleResult {
        phase = FlowPhase.CLOSING; refusal = reason; covered = cover
        if (reason == VaultStatusCode.INTERNAL) work.fault()
        return if (cover) emit(0, LifecycleEffect.FLOW_COVER, LifecycleEffect.FLOW_RETIRE) else emit(0, LifecycleEffect.FLOW_RETIRE)
    }
    private fun cover() = if (covered) emit(0) else { covered = true; emit(0, LifecycleEffect.FLOW_COVER) }
    private fun settle(): LifecycleResult {
        val before = phase
        if (phase == FlowPhase.CLOSING && retired && !worker) phase = FlowPhase.DRAINED
        if (phase == FlowPhase.DRAINED && hidden) phase = FlowPhase.CLOSED
        return if (phase == before) emit(0) else emit(0, LifecycleEffect.FLOW_CHANGED)
    }
    override fun event(event: Int, ticket: Long, facts: Int): LifecycleResult {
        events.add(event to facts)
        val open = phase < FlowPhase.CLOSING
        val fault = facts and AdmissionFact.CLEANUP_FAULT != 0
        return when {
            event == LifecycleEvent.SCAN_START -> if (startStatus != 0) emit(startStatus) else {
                adopt(); phase = FlowPhase.SCANNING; emit(0)
            }
            event == LifecycleEvent.CAMERA_CLOSED && phase == FlowPhase.STOPPING -> { phase = FlowPhase.CANDIDATE; emit(0) }
            event == LifecycleEvent.ADDRESS_VERIFY && phase == FlowPhase.CANDIDATE -> {
                phase = VERIFYING; worker = true; emit(0, LifecycleEffect.ADDRESS_VERIFY)
            }
            event == LifecycleEvent.SCAN_CANCEL || event == LifecycleEvent.FLOW_END ->
                if (open) close(0, event == LifecycleEvent.FLOW_END)
                else if (event == LifecycleEvent.FLOW_END) cover() else emit(0)
            event == LifecycleEvent.WORK_FAILED -> close(VaultStatusCode.INVALID_HANDLE, true)
            event == LifecycleEvent.WORK_DONE && phase == VERIFYING -> {
                worker = false
                val status = packet?.takeIf { it.size >= 4 }?.let { ByteBuffer.wrap(it).int } ?: 0
                if (fault) close(VaultStatusCode.INTERNAL, true)
                else if (status != 0) close(status, true)
                else { phase = FlowPhase.PRESENTING; emit(0, LifecycleEffect.FLOW_CHANGED) }
            }
            event == LifecycleEvent.WORK_DONE -> { worker = false; settle() }
            event == LifecycleEvent.EFFECTS_DONE && !open -> {
                retired = true
                if (fault) { refusal = VaultStatusCode.INTERNAL; work.fault(); cover() }
                settle()
            }
            event == LifecycleEvent.HIDDEN && !open -> { hidden = true; settle() }
            else -> emit(VaultStatusCode.PENDING)
        }
    }
    override fun fragment(ticket: Long, text: ByteArray): LifecycleResult {
        if (phase != FlowPhase.SCANNING || !text.contentEquals(syntheticReceiveAddress())) return emit(0)
        phase = FlowPhase.STOPPING
        return LifecycleResult(effects = LifecycleEffect.CAMERA_CLOSE, reply = CameraFrame.TERMINAL)
    }
    override fun snapshot(ticket: Long) = phase.toLong() shl 32 or refusal.toLong()
    override fun verify(ticket: Long): ByteArray? { verifications++; duringVerify(); return packet?.copyOf() }

    private companion object { const val VERIFYING = 4 }
}

/** An address owner for fixtures that never scan an address. */
internal fun idleAddressScans(scheduler: VaultScheduler = RoundScheduler()): AndroidVaultAddressScan {
    val flow = TestAddressFlow()
    return AndroidVaultAddressScan(scheduler, flow, { false }, {}, {}, TestPrivateWork(), { null })
        .also { flow.scans = it }
}
