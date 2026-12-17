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
                if (result.status !in setOf(1, 7, 9, 13) || packet.drop(4).any { it != 0.toByte() }) failClosed()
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
        "verdict" to VERDICTS.getValue(verdict),
        "addressKind" to KINDS.getValue(addressKind),
        "activeNetwork" to NETWORKS.getValue(activeNetwork),
        "detectedNetwork" to NETWORKS.getValue(detectedNetwork),
        "receiverMask" to receiverMask,
        "orchardState" to STATES.getValue(orchardState),
        "saplingState" to STATES.getValue(saplingState),
        "transparentState" to STATES.getValue(transparentState),
        "unsupportedMask" to unsupportedMask, "searchLimit" to searchLimit,
        "address" to address.toString(Charsets.US_ASCII),
    )
    override fun close() { address.fill(0) }

    companion object {
        private const val PACKET_BYTES = 560
        private const val HEADER_BYTES = 48
        private const val SEARCH_LIMIT = 256
        private const val PQ_RECEIVE = 0x20
        private val VERDICTS = mapOf(1 to "ownedReceive", 2 to "ownedChange", 3 to "ownedMixed",
            4 to "foreign", 5 to "inconclusive", 6 to "partial", 7 to "mixedMismatch",
            8 to "unsupported", 9 to "wrongNetwork", 10 to "unavailableNetwork")
        private val KINDS = mapOf(1 to "UA", 2 to "P2PKH", 3 to "P2SH", 4 to "TEX", 5 to "Sapling", 6 to "Sprout")
        private val NETWORKS = mapOf(1 to "mainnet", 2 to "testnet", 3 to "regtest")
        private val STATES = mapOf(0 to "absent", 1 to "ownedReceive", 2 to "ownedChange",
            3 to "foreign", 4 to "notFoundInWindow", 5 to "notChecked")

        fun validate(packet: ByteArray, expected: ByteArray, expectedNetwork: Int) {
            parse(packet, expected, expectedNetwork).close()
        }

        fun parse(packet: ByteArray, expected: ByteArray, expectedNetwork: Int): VaultAddressVerification {
            if (packet.size != PACKET_BYTES) failClosed()
            val fields = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
            val status = fields.int
            val values = IntArray(11) { fields.int }
            if (status != 0) {
                if (status !in setOf(1, 2, 4, 5, 7, 9, 14, 15) || packet.drop(4).any { it != 0.toByte() }) failClosed()
                throw VaultFailure(when (status) {
                    4 -> VaultFailureCode.BUSY
                    5 -> VaultFailureCode.EXPIRED
                    9 -> VaultFailureCode.STORAGE
                    7, 14, 15 -> VaultFailureCode.UNAVAILABLE
                    else -> VaultFailureCode.NATIVE
                })
            }
            val verdict = values[0]; val kind = values[1]; val active = values[2]
            val detected = values[3]; val receivers = values[4]; val orchard = values[5]
            val sapling = values[6]; val transparent = values[7]; val unsupported = values[8]
            val limit = values[9]; val count = values[10]
            if (verdict !in VERDICTS || kind !in KINDS || active !in 1..2 || detected !in NETWORKS ||
                active != expectedNetwork || unsupported != (receivers and 0x18) ||
                orchard !in STATES || sapling !in STATES || transparent !in STATES ||
                !(legalKindMask(kind, receivers) || (kind == 1 && receivers == PQ_RECEIVE)) ||
                count !in 1..512 || count != expected.size || expected.any { it.toInt() !in 0x21..0x7e } ||
                (0 until count).any { packet[HEADER_BYTES + it] != expected[it] } ||
                (HEADER_BYTES + count until PACKET_BYTES).any { packet[it] != 0.toByte() }) failClosed()
            validateStates(verdict, active, detected, receivers, orchard, sapling, transparent, unsupported, limit)
            return VaultAddressVerification(verdict, kind, active, detected, receivers, orchard,
                sapling, transparent, unsupported, limit, packet.copyOfRange(HEADER_BYTES, HEADER_BYTES + count))
        }

        private fun validateStates(verdict: Int, active: Int, detected: Int, receivers: Int,
            orchard: Int, sapling: Int, transparent: Int, unsupported: Int, limit: Int) {
            if (receivers == PQ_RECEIVE) {
                if (active != detected || verdict != 1 || orchard != 0 || sapling != 0 ||
                    transparent != 1 || unsupported != 0 || limit != 0) failClosed()
                return
            }
            val hasO = receivers and 1 != 0
            val hasS = receivers and 4 != 0
            val hasT = receivers and 2 != 0
            if (hasO == (orchard == 0) || orchard == 4 || hasS == (sapling == 0) || sapling == 4 ||
                hasT == (transparent == 0) || transparent == 3) failClosed()
            if (detected == 3 || detected != active) {
                if (verdict != (if (detected == 3) 10 else 9) ||
                    orchard != (if (hasO) 5 else 0) ||
                    sapling != (if (hasS) 5 else 0) ||
                    transparent != (if (hasT) 5 else 0) || limit != 0) failClosed()
                return
            }
            if (hasO && orchard !in 1..3 || hasS && sapling !in 1..3 ||
                hasT && transparent !in setOf(1, 2, 4) ||
                hasT && limit != SEARCH_LIMIT || !hasT && limit != 0) failClosed()
            val states = listOfNotNull(orchard.takeIf { hasO }, sapling.takeIf { hasS },
                transparent.takeIf { hasT })
            val expected = when {
                unsupported == 0 && states.all { it in 1..2 } -> when {
                    states.all { it == 1 } -> 1
                    states.all { it == 2 } -> 2
                    else -> 3
                }
                hasO && orchard == 3 || hasS && sapling == 3 ->
                    if (receivers == 1 || receivers == 4) 4 else 7
                unsupported != 0 && states.any { it in 1..2 } -> 6
                !hasO && !hasS && !hasT -> 8
                else -> 5
            }
            if (verdict != expected) failClosed()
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

internal class AndroidVaultAddressScan(
    private val coordinator: AndroidVaultCoordinator,
    private val scheduler: VaultScheduler,
    private val foreground: () -> Boolean,
    private val cameraOccupied: () -> Boolean,
    private val beginNative: () -> ByteArray,
    private val classifyCandidate: (ByteArray) -> ByteArray,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val cancelNative: (ByteArray) -> Int,
    private val revoke: (String, Boolean) -> Unit,
    private val protect: () -> Unit,
    private val selectedNetwork: () -> Int,
    private val work: PrivateWork,
    private val rootWork: (String) -> PrivateWorkRegistration?,
) {
    data class Adoption(val handle: String)
    private enum class Phase { PREPARING, SCANNING, COMPLETING, STOPPING_CAMERA, CANDIDATE, AUTHORIZING, PRESENTING, RETIRING }
    private class Operation(val id: String, val network: Int, val ticket: Long?,
        val parentWork: PrivateWorkRegistration? = null) {
        @Volatile var phase = Phase.PREPARING
        var handle: ByteArray? = null
        var alias: String? = null
        var candidate: ByteArray? = null
        var result: VaultAddressVerification? = null
        var completion: ((Result<Map<String, Any>>) -> Unit)? = null
        var cleanup: Result<Boolean>? = null
        val acknowledgements = mutableListOf<(Result<Boolean>) -> Unit>()
        val cleanupWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    }
    @Volatile private var operation: Operation? = null
    private fun randomAlias(): String = unifiedIdentity(
        ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
    ) ?: throw VaultFailure(VaultFailureCode.NATIVE)

    val hasOwner get() = operation != null
    val hasCleanupFault get() = work.faulted || coordinator.hasCleanupFault

    fun start(id: String, completion: (Result<Adoption>) -> Unit) {
        scheduler.requireMain()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            hasOwner || coordinator.isBusy || cameraOccupied() -> VaultFailureCode.BUSY
            !foreground() -> VaultFailureCode.INACTIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        var current: Operation? = null
        try {
            val parent = rootWork(id)
            if (parent != null && (parent.kind != RustPrivateWork.ADDRESS_SCAN || !parent.live))
                throw VaultFailure(VaultFailureCode.CANCELLED)
            val begun = consumeNativeLeasePacket(beginNative())
            val network = selectedNetwork()
            if (network !in 1..2) throw VaultFailure(VaultFailureCode.NATIVE)
            val admitted = Operation(id, network, if (parent == null) work.begin() else null, parent)
            current = admitted; operation = admitted; admitted.handle = begun.lease
            admitted.alias = randomAlias()
            activeFailure(admitted)?.let { throw VaultFailure(it) }
            if (!registerCamera(admitted.alias!!)) throw VaultFailure(VaultFailureCode.NATIVE)
            if (operation !== admitted || admitted.phase != Phase.PREPARING) {
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
            }
            activeFailure(admitted)?.let { throw VaultFailure(it) }
            admitted.phase = Phase.SCANNING
            if (runCatching { completion(Result.success(Adoption(admitted.alias!!))) }.isFailure) retire(admitted, VaultFailureCode.NATIVE)
        } catch (failure: Exception) {
            if (current?.handle == null && failure !is VaultBeginRejection) work.fault()
            val code = if (failure is VaultBeginRejection) failure.code else (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
            current?.let { retire(it, code) }
            runCatching { completion(Result.failure(VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else code))) }
        }
    }

    fun ownsHandle(handle: String) = operation?.alias == handle
    fun owns(id: String, handle: String) = operation?.let { it.id == id && it.alias == handle && it.phase != Phase.RETIRING } == true
    fun presentationReady(id: String, handle: String) = operation?.let {
        it.id == id && it.alias == handle && it.phase == Phase.PRESENTING && it.result != null && activeFailure(it) == null
    } == true
    fun ownsCamera(handle: String) = operation?.alias == handle

    fun adoptCandidate(id: String, lease: NativeLease, candidate: ByteArray,
        stopped: UnifiedStoppedTransfer, network: Int, parentWork: PrivateWorkRegistration): Result<Adoption> = runCatching {
        scheduler.requireMain()
        if (hasCleanupFault || hasOwner || network !in 1..2 || selectedNetwork() != network ||
            parentWork.kind != RustPrivateWork.UNIFIED_SCAN || !parentWork.live) {
            if (runCatching { cancelNative(lease.lease) }.getOrNull() !in setOf(0, 2, 5)) work.fault()
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val current = Operation(id, network, null, parentWork)
        current.handle = lease.lease.copyOf()
        current.candidate = candidate.copyOf(); operation = current
        try {
            current.alias = randomAlias()
            stopped.claim(current.alias!!); activeFailure(current)?.let { throw VaultFailure(it) }
            current.phase = Phase.CANDIDATE
            Adoption(current.alias!!)
        } catch (failure: Exception) {
            retire(current, (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE); throw failure
        }
    }

    fun cancelAndDrain(id: String, userCancelled: Boolean = false, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain(); val current = operation
        if (current == null) { completion(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(Unit)); return }
        if (current.id != id) { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return }
        retire(current, VaultFailureCode.CANCELLED, userCancelled)
        val cleanup = current.cleanup
        if (cleanup != null) completion(cleanup.map { Unit }) else current.cleanupWaiters.add(completion)
    }
    fun allowsCamera(handle: String) = operation?.let { it.phase == Phase.SCANNING && it.alias == handle && activeFailure(it) == null } == true

    fun acceptCandidate(handle: String, text: String, completeCamera: () -> Boolean): Boolean {
        scheduler.requireMain(); val current = operation ?: return false
        if (current.alias != handle || current.phase != Phase.SCANNING) return false
        activeFailure(current)?.let { retire(current, it); return false }
        if (text.length !in 1..512 || text.any { it.code !in 0x21..0x7e }) return false
        val bytes = text.toByteArray(Charsets.US_ASCII)
        val classified = runCatching { VaultAddressClassification.parse(classifyCandidate(bytes), bytes.size) }.getOrElse {
            bytes.fill(0); retire(current, VaultFailureCode.STORAGE); return false
        }
        if (classified.status != 0 || classified.category != 1) {
            bytes.fill(0)
            when (classified.status) {
                0, 1 -> Unit
                9 -> retire(current, VaultFailureCode.STORAGE)
                else -> retire(current, VaultFailureCode.NATIVE)
            }
            return false
        }
        current.candidate = bytes; current.phase = Phase.COMPLETING
        if (!runCatching(completeCamera).getOrDefault(false)) { retire(current, VaultFailureCode.NATIVE); return false }
        if (operation !== current || current.phase != Phase.COMPLETING) return false
        activeFailure(current)?.let { retire(current, it); return false }
        current.phase = Phase.STOPPING_CAMERA; return true
    }

    fun cameraStopped(handle: String): Boolean {
        scheduler.requireMain(); val current = operation ?: return false
        if (current.alias != handle || current.phase != Phase.STOPPING_CAMERA) return false
        activeFailure(current)?.let { retire(current, it); return false }
        current.phase = Phase.CANDIDATE; return true
    }

    fun verify(id: String, completion: (Result<Map<String, Any>>) -> Unit) {
        scheduler.requireMain(); val current = operation
        if (current == null || current.id != id) { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return }
        if (current.phase != Phase.CANDIDATE) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.completion = completion; activeFailure(current)?.let { retire(current, it); return }
        current.phase = Phase.AUTHORIZING
        try {
            val deadline = protectedActionDeadline(scheduler.now())
            if (deadline == null) { retire(current, VaultFailureCode.EXPIRED); return }
            coordinator.verifyAddress(current.handle!!, current.candidate!!, current.network, deadline) { verified ->
                if (operation !== current || current.phase != Phase.AUTHORIZING) return@verifyAddress
                verified.exceptionOrNull()?.let { retire(current, (it as? VaultFailure)?.code ?: VaultFailureCode.NATIVE); return@verifyAddress }
                activeFailure(current)?.let { retire(current, it); return@verifyAddress }
                current.result = runCatching { VaultAddressVerification.parse(verified.getOrThrow()!!, current.candidate!!, current.network) }
                    .getOrElse { failure -> retire(current, (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE); return@verifyAddress }
                activeFailure(current)?.let { retire(current, it); return@verifyAddress }
                current.candidate?.fill(0); current.candidate = null; current.phase = Phase.PRESENTING
                val callback = current.completion; current.completion = null
                if (runCatching { callback?.invoke(Result.success(current.result!!.presentation(current.alias!!))) }.isFailure) retire(current, VaultFailureCode.NATIVE)
            }
        } catch (_: Exception) { retire(current, VaultFailureCode.NATIVE) }
    }

    fun cancel(id: String): Boolean { scheduler.requireMain(); val current = operation?.takeIf { it.id == id } ?: return false; retire(current, VaultFailureCode.CANCELLED); return true }
    fun cancelHandle(handle: String) { scheduler.requireMain(); operation?.takeIf { it.alias == handle }?.let { retire(it, VaultFailureCode.CANCELLED) } }
    fun interrupt() { scheduler.requireMain(); operation?.let { retire(it, VaultFailureCode.CANCELLED) } }
    fun applyRetirements() {
        scheduler.requireMain()
        val current = operation ?: return
        val ticket = current.ticket ?: return // Unified owns its retained root registration.
        when (work.retirement(ticket)) {
            PrivateWorkRetirement.LIVE -> Unit
            PrivateWorkRetirement.UNKNOWN -> retire(current, VaultFailureCode.STORAGE)
            else -> retire(current, VaultFailureCode.CANCELLED)
        }
    }
    fun acknowledgeHidden(id: String, completion: (Result<Boolean>) -> Unit) {
        scheduler.requireMain(); val current = operation
        if (current == null || current.id != id) { completion(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(false)); return }
        if (current.phase != Phase.RETIRING) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.acknowledgements.add(completion); finishAcknowledged(current)
    }
    private fun activeFailure(current: Operation): VaultFailureCode? = when {
        hasCleanupFault -> VaultFailureCode.STORAGE
        current.parentWork != null && !current.parentWork.live -> VaultFailureCode.CANCELLED
        current.parentWork == null && current.ticket == null -> VaultFailureCode.BUSY
        current.ticket != null && work.retirement(current.ticket) != PrivateWorkRetirement.LIVE ->
            if (work.faulted) VaultFailureCode.STORAGE else VaultFailureCode.CANCELLED
        !foreground() -> VaultFailureCode.CANCELLED
        else -> null
    }

    private fun retire(current: Operation, reason: VaultFailureCode, userCancelled: Boolean = false) {
        if (operation !== current) return
        val userCancellation = userCancelled && !hasCleanupFault
        if (current.phase == Phase.RETIRING) { if (!userCancellation) protect(); return }
        current.phase = Phase.RETIRING; if (reason == VaultFailureCode.STORAGE) work.fault()
        current.result?.close(); current.result = null
        if (runCatching { revoke(current.id, userCancellation) }.isFailure) work.fault()
        current.alias?.let { if (runCatching { clearCamera(it) }.isFailure) work.fault() }
        current.handle?.let { if (runCatching { cancelNative(it) }.getOrNull() !in setOf(0, 2, 5)) work.fault() }
        if (hasCleanupFault) protect()
        coordinator.cancel { cleanup ->
            if (cleanup.isFailure) work.fault()
            current.handle?.fill(0); current.handle = null
            current.candidate?.fill(0); current.candidate = null
            val callback = current.completion; current.completion = null
            val failure = VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else reason)
            runCatching { callback?.invoke(Result.failure(failure)) }
            if (hasCleanupFault) protect()
            current.cleanup = if (hasCleanupFault) Result.failure(failure) else Result.success(true)
            current.cleanupWaiters.toList().also { current.cleanupWaiters.clear() }.forEach { waiter -> runCatching { waiter(checkNotNull(current.cleanup).map { Unit }) } }
            finishAcknowledged(current)
        }
    }
    private fun finishAcknowledged(current: Operation) {
        if (operation !== current || current.acknowledgements.isEmpty()) return
        val cleanup = current.cleanup ?: return
        operation = null
        current.ticket?.let(work::end)
        if (hasCleanupFault) protect()
        val settled = if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else cleanup
        current.acknowledgements.toList().also { current.acknowledgements.clear() }.forEach { runCatching { it(settled) } }
    }
}
