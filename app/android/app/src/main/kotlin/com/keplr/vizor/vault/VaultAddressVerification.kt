package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.SecureRandom

internal data class VaultAddressClassification(
    val status: Int, val category: Int, val detectedNetwork: Int,
    val addressKind: Int, val receiverMask: Int,
) {
    companion object {
        fun parse(packet: ByteArray, candidateLength: Int): VaultAddressClassification {
            if (packet.size != 20) failClosed()
            val fields = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val result = VaultAddressClassification(fields.int, fields.int, fields.int, fields.int, fields.int)
            if (result.status != 0) {
                if (result.status !in addressClassificationErrors || packet.drop(4).any { it != 0.toByte() }) failClosed()
                return result
            }
            if (result.category !in 1..4) failClosed()
            if (candidateLength !in 1..4096 ||
                result.category == 1 && candidateLength > 512 ||
                result.category == 2 && candidateLength <= 512) failClosed()
            if (result.category in 3..4) {
                if (result.detectedNetwork != 0 || result.addressKind != 0 || result.receiverMask != 0) failClosed()
            } else if (result.detectedNetwork !in 1..3 || !legalKindMask(result.addressKind, result.receiverMask) ||
                result.category == 2 && result.addressKind != 1) failClosed()
            return result
        }
    }
}

// No raw camera candidate, protected record or authentication object enters Dart.
internal class VaultAddressVerification private constructor(
    private val verdict: Int, private val addressKind: Int,
    private val activeNetwork: Int, private val detectedNetwork: Int,
    private val receiverMask: Int, private val orchardState: Int,
    private val saplingState: Int, private val transparentState: Int, private val unsupportedMask: Int,
    private val searchLimit: Int, private val address: ByteArray,
) : AutoCloseable {
    fun presentation(handle: String): Map<String, Any> = mapOf(
        "handle" to handle, "accountIndex" to 0,
        "verdict" to addressVerdictLabels.getValue(verdict),
        "addressKind" to addressKindLabels.getValue(addressKind),
        "activeNetwork" to addressNetworkLabels.getValue(activeNetwork),
        "detectedNetwork" to addressNetworkLabels.getValue(detectedNetwork),
        "receiverMask" to receiverMask,
        "orchardState" to addressComponentStateLabels.getValue(orchardState),
        "saplingState" to addressComponentStateLabels.getValue(saplingState),
        "transparentState" to addressComponentStateLabels.getValue(transparentState),
        "unsupportedMask" to unsupportedMask, "searchLimit" to searchLimit,
        "address" to address.toString(Charsets.US_ASCII),
    )
    override fun close() { address.fill(0) }

    companion object {
        private const val PACKET_BYTES = 560
        private const val HEADER_BYTES = 48
        private const val PQ_RECEIVE = 0x20

        /** Rust binds the address and network to the check; this checks the shape. */
        fun parse(packet: ByteArray): VaultAddressVerification {
            if (packet.size != PACKET_BYTES) failClosed()
            val fields = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val status = fields.int
            val values = IntArray(11) { fields.int }
            if (status != 0) {
                if (packet.drop(4).any { it != 0.toByte() }) failClosed()
                throw VaultFailure(addressVerificationFailure(status))
            }
            val verdict = values[0]; val kind = values[1]; val active = values[2]
            val detected = values[3]; val receivers = values[4]; val orchard = values[5]
            val sapling = values[6]; val transparent = values[7]; val unsupported = values[8]
            val limit = values[9]; val count = values[10]
            if (verdict !in addressVerdictLabels || kind !in addressKindLabels || active !in 1..2 || detected !in addressNetworkLabels ||
                orchard !in addressComponentStateLabels || sapling !in addressComponentStateLabels || transparent !in addressComponentStateLabels ||
                !(legalKindMask(kind, receivers) || (kind == 1 && receivers == PQ_RECEIVE)) ||
                count !in 1..512 || (0 until count).any { packet[HEADER_BYTES + it].toInt() !in 0x21..0x7e } ||
                (HEADER_BYTES + count until PACKET_BYTES).any { packet[it] != 0.toByte() }) failClosed()
            return VaultAddressVerification(verdict, kind, active, detected, receivers, orchard,
                sapling, transparent, unsupported, limit, packet.copyOfRange(HEADER_BYTES, HEADER_BYTES + count))
        }
    }
}

private fun legalKindMask(kind: Int, mask: Int): Boolean = when (kind) {
    1 -> mask in 1..0x1f && mask and 0x0a != 0x0a
    2, 4 -> mask == 2
    3 -> mask == 8
    5 -> mask == 4
    6 -> mask == 16
    else -> false
}
private fun failClosed(): Nothing = throw VaultFailure(VaultFailureCode.STORAGE)

internal interface AddressFlowNative {
    fun event(event: Int, ticket: Long, facts: Int): LifecycleResult
    fun fragment(ticket: Long, text: ByteArray): LifecycleResult
    /** The phase in the high half, the refusal status in the low half. */
    fun snapshot(ticket: Long): Long
    fun verify(ticket: Long): ByteArray?
}

/**
 * Runs the address check Rust orders. Rust owns the phase, the candidate, the
 * deadline and what a close waits for. This keeps the camera alias, the shown
 * result and the callers still owed an answer, on the scope's own root.
 * Everything here belongs to the main thread except the verify worker.
 */
internal class AndroidVaultAddressScan(
    private val scheduler: VaultScheduler,
    private val native: AddressFlowNative,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val revoke: (String) -> Unit,
    private val protect: () -> Unit,
    private val work: PrivateWork,
    private val root: (String) -> AndroidVaultStorageGate.Owner?,
) {
    data class Adoption(val handle: String)
    private class Flow(val id: String, val alias: String, val root: AndroidVaultStorageGate.Owner, val ticket: Long) {
        var result: VaultAddressVerification? = null
        var verified: ((Result<Map<String, Any>>) -> Unit)? = null
        val drained = mutableListOf<(Result<Unit>) -> Unit>()
        val hidden = mutableListOf<(Result<Boolean>) -> Unit>()
    }
    private var flow: Flow? = null
    private var closeCamera: () -> Boolean = { false }
    private fun phase(current: Flow) = (native.snapshot(current.ticket) ushr 32).toInt()
    private fun randomAlias(): String = unifiedIdentity(
        ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
    ) ?: throw VaultFailure(VaultFailureCode.NATIVE)

    val hasOwner get() = flow != null
    val hasCleanupFault get() = work.faulted

    fun start(id: String, completion: (Result<Adoption>) -> Unit) {
        scheduler.requireMain()
        completion(runCatching {
            if (flow != null) throw VaultFailure(VaultFailureCode.BUSY)
            val owner = root(id)
            val parent = owner?.privateWork?.takeIf { it.kind == PrivateWorkCode.ADDRESS_SCAN }
                ?: throw VaultFailure(VaultFailureCode.CANCELLED)
            val current = Flow(id, randomAlias(), owner, parent.ticket).also { flow = it }
            val status = report(LifecycleEvent.SCAN_START, current)
            if (status != 0) { flow = null; throw VaultFailure(addressVerificationFailure(status)) }
            if (phase(current) != FlowPhase.SCANNING) throw failure(current)
            Adoption(current.alias)
        })
    }

    /** Rust already moved the unified candidate into a check on the root's work. */
    fun adoptCandidate(id: String, stopped: UnifiedStoppedTransfer): Result<Adoption> = runCatching {
        scheduler.requireMain()
        val owner = root(id)
        val ticket = owner?.privateWork?.ticket ?: throw VaultFailure(VaultFailureCode.STORAGE)
        try {
            if (flow != null || !foreground()) throw VaultFailure(VaultFailureCode.CANCELLED)
            val current = Flow(id, randomAlias(), owner, ticket)
            stopped.claim(current.alias)
            flow = current
            Adoption(current.alias)
        } catch (failure: Exception) { native.event(LifecycleEvent.FLOW_END, ticket, 0); throw failure }
    }

    fun ownsHandle(handle: String) = flow?.alias == handle
    fun owns(id: String, handle: String) = flow?.let { it.id == id && it.alias == handle && phase(it) < FlowPhase.CLOSING } == true
    fun allowsCamera(handle: String) = flow?.let { it.alias == handle && foreground() && phase(it) == FlowPhase.SCANNING } == true

    fun acceptCandidate(handle: String, text: String, completeCamera: () -> Boolean): Boolean {
        scheduler.requireMain()
        val current = flow?.takeIf { it.alias == handle } ?: return false
        val bytes = text.toByteArray()
        closeCamera = completeCamera
        try {
            val result = native.fragment(current.ticket, bytes)
            return result.effects and LifecycleEffect.CAMERA_CLOSE != 0 && phase(current) == FlowPhase.STOPPING
        } finally { bytes.fill(0); closeCamera = { false } }
    }
    fun cameraStopped(handle: String): Boolean {
        scheduler.requireMain()
        val current = flow?.takeIf { it.alias == handle } ?: return false
        return report(LifecycleEvent.CAMERA_CLOSED, current) == 0 && phase(current) == FlowPhase.CANDIDATE
    }
    fun verify(id: String, completion: (Result<Map<String, Any>>) -> Unit) {
        scheduler.requireMain()
        val current = flow?.takeIf { it.id == id }
        if (current == null) { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return }
        if (current.verified != null) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.verified = completion
        val status = report(LifecycleEvent.ADDRESS_VERIFY, current)
        if (status != 0) answer(current, Result.failure(VaultFailure(addressVerificationFailure(status))))
    }

    fun cancel(id: String, userCancelled: Boolean = false): Boolean {
        scheduler.requireMain()
        val current = flow?.takeIf { it.id == id } ?: return false
        report(if (userCancelled) LifecycleEvent.SCAN_CANCEL else LifecycleEvent.FLOW_END, current)
        return true
    }
    fun cancelHandle(handle: String) { if (ownsHandle(handle)) interrupt() }
    fun interrupt() { flow?.let { cancel(it.id) } }
    fun cancelAndDrain(id: String, userCancelled: Boolean = false, completion: (Result<Unit>) -> Unit) {
        val current = flow
        if (current == null) { completion(settled(Unit)); return }
        if (current.id != id) { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return }
        current.drained.add(completion)
        cancel(id, userCancelled)
        changed(current)
    }
    fun acknowledgeHidden(id: String, completion: (Result<Boolean>) -> Unit) {
        scheduler.requireMain()
        val current = flow?.takeIf { it.id == id }
        if (current == null) { completion(settled(false)); return }
        current.hidden.add(completion)
        val status = report(LifecycleEvent.HIDDEN, current)
        if (status != 0 && current.hidden.remove(completion))
            completion(Result.failure(VaultFailure(addressVerificationFailure(status))))
    }

    /** Runs one address effect of a lifecycle result. */
    fun effect(effect: Int) {
        val current = flow ?: return
        when (effect) {
            LifecycleEffect.CAMERA_REGISTER -> if (!attempt { registerCamera(current.alias) }) report(LifecycleEvent.WORK_FAILED, current)
            LifecycleEffect.CAMERA_CLOSE -> if (!attempt(closeCamera)) report(LifecycleEvent.WORK_FAILED, current)
            LifecycleEffect.ADDRESS_VERIFY -> runVerify(current)
            LifecycleEffect.FLOW_COVER -> protect()
            LifecycleEffect.FLOW_RETIRE -> {
                current.result?.close(); current.result = null
                val revoked = attempt { revoke(current.id); true }
                val cleared = attempt { clearCamera(current.alias); true }
                report(LifecycleEvent.EFFECTS_DONE, current, fault = !revoked || !cleared)
            }
            LifecycleEffect.FLOW_CHANGED -> changed(current)
        }
    }

    private fun attempt(body: () -> Boolean) = runCatching(body).getOrDefault(false)
    private fun report(event: Int, current: Flow, fault: Boolean = false) = native.event(event, current.ticket,
        (if (foreground()) AdmissionFact.FOREGROUND else 0) or (if (fault) AdmissionFact.CLEANUP_FAULT else 0)).status
    private fun <T> settled(value: T): Result<T> =
        if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(value)
    private fun failure(current: Flow) = VaultFailure(native.snapshot(current.ticket).toInt()
        .let { if (it == 0) VaultFailureCode.CANCELLED else addressVerificationFailure(it) })
    private fun answer(current: Flow, value: Result<Map<String, Any>>) {
        val verified = current.verified; current.verified = null
        if (runCatching { verified?.invoke(value) }.isFailure && value.isSuccess) report(LifecycleEvent.FLOW_END, current)
    }

    private fun runVerify(current: Flow) {
        // The use keeps the root, and so the ticket, until the worker returned.
        val use = runCatching { current.root.acquireUse() }.getOrNull()
        fun done(result: Result<VaultAddressVerification>?) {
            current.result = result?.getOrNull()
            report(LifecycleEvent.WORK_DONE, current,
                fault = (result?.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.STORAGE)
            if (phase(current) != FlowPhase.PRESENTING) { current.result?.close(); current.result = null }
            use?.close()
        }
        if (use == null || runCatching { scheduler.worker {
            val packet = runCatching { native.verify(current.ticket) }.getOrNull() ?: ByteArray(0)
            val result = runCatching { VaultAddressVerification.parse(packet) }
            packet.fill(0)
            scheduler.main { done(result) }
        } }.isFailure) done(null)
    }
    private fun changed(current: Flow) {
        val phase = phase(current)
        if (phase == FlowPhase.PRESENTING) current.result?.let { answer(current, Result.success(it.presentation(current.alias))) }
        if (phase < FlowPhase.DRAINED) return
        answer(current, Result.failure(failure(current)))
        current.drained.toList().also { current.drained.clear() }.forEach { runCatching { it(settled(Unit)) } }
        if (phase != FlowPhase.CLOSED) return
        if (flow === current) flow = null
        current.hidden.toList().also { current.hidden.clear() }.forEach { runCatching { it(settled(true)) } }
    }
}
