package com.chainapsis.seal

import java.nio.ByteBuffer

// No raw camera candidate, protected record or authentication object enters Dart.
internal class VaultAddressVerification private constructor(
    val ownership: Int, private val address: ByteArray,
) : AutoCloseable {
    fun presentation(handle: String, network: String): Map<String, Any> = mapOf(
        "handle" to handle, "network" to network, "accountIndex" to 0,
        "ownership" to when (ownership) { 1 -> "external"; 2 -> "internal"; else -> "notOwned" },
        "address" to address.toString(Charsets.US_ASCII),
    )
    override fun close() { address.fill(0) }

    companion object {
        fun validate(packet: ByteArray, expected: ByteArray) {
            if (packet.size != 140) throw VaultFailure(VaultFailureCode.STORAGE)
            val fields = ByteBuffer.wrap(packet)
            val status = fields.int
            val ownership = fields.int
            val count = fields.int
            if (status != 0) {
                if (status !in setOf(1, 2, 4, 5, 9, 14, 15) ||
                    (4 until packet.size).any { packet[it] != 0.toByte() }) {
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                throw VaultFailure(when (status) {
                    5 -> VaultFailureCode.EXPIRED
                    4 -> VaultFailureCode.BUSY
                    14, 15 -> VaultFailureCode.UNAVAILABLE
                    else -> VaultFailureCode.NATIVE
                })
            }
            if (ownership !in 1..3 || count !in 1..128 || count != expected.size ||
                (0 until count).any { packet[12 + it] != expected[it] } ||
                (12 + count until 140).any { packet[it] != 0.toByte() }) {
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
        }
        fun parse(packet: ByteArray, expected: ByteArray): VaultAddressVerification {
            validate(packet, expected)
            return VaultAddressVerification(ByteBuffer.wrap(packet).getInt(4), packet.copyOfRange(12, 12 + expected.size))
        }
    }
}

internal class AndroidVaultAddressScan(
    private val coordinator: AndroidVaultCoordinator,
    private val scheduler: VaultScheduler,
    private val foreground: () -> Boolean,
    private val cameraOccupied: () -> Boolean,
    private val beginNative: () -> ByteArray,
    private val validateCandidate: (ByteArray) -> Int,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val cancelNative: (ByteArray) -> Int,
    private val revoke: (String) -> Unit,
    private val networkName: () -> String,
) {
    data class Adoption(val handle: String, val lifetime: AndroidQrLifetime)
    private enum class Phase { PREPARING, SCANNING, COMPLETING, STOPPING_CAMERA, CANDIDATE, AUTHORIZING, PRESENTING, RETIRING }
    private class Operation(val id: String, val lifetime: AndroidQrLifetime) {
        @Volatile var phase = Phase.PREPARING
        var handle: ByteArray? = null
        var hex: String? = null
        var candidate: ByteArray? = null
        var result: VaultAddressVerification? = null
        var completion: ((Result<Map<String, Any>>) -> Unit)? = null
        var timer: AutoCloseable? = null
        var cleanup: Result<Boolean>? = null
        val acknowledgements = mutableListOf<(Result<Boolean>) -> Unit>()
        val cleanupWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    }
    @Volatile private var operation: Operation? = null
    @Volatile private var cleanupFault = false
    val hasOwner get() = operation != null
    val hasCleanupFault get() = cleanupFault || coordinator.hasCleanupFault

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
            val begun = consumeQrLifetimeLeasePacket(beginNative(), scheduler.now())
            val admitted = Operation(id, begun.lifetime)
            current = admitted
            operation = admitted
            admitted.handle = begun.lease
            admitted.hex = admitted.handle!!.joinToString("") { "%02x".format(it) }
            scheduleExpiry(admitted)
            activeFailure(admitted)?.let { throw VaultFailure(it) }
            if (!registerCamera(admitted.hex!!)) throw VaultFailure(VaultFailureCode.NATIVE)
            if (operation !== admitted || admitted.phase != Phase.PREPARING) {
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
            }
            activeFailure(admitted)?.let { throw VaultFailure(it) }
            admitted.phase = Phase.SCANNING
            if (runCatching { completion(Result.success(Adoption(admitted.hex!!, admitted.lifetime))) }.isFailure) {
                retire(admitted, VaultFailureCode.NATIVE)
            }
        } catch (failure: Exception) {
            // An ambiguous begin without an exact identity cannot be reset safely.
            if (current?.handle == null && failure !is VaultBeginRejection) cleanupFault = true
            val code = if (failure is VaultBeginRejection) failure.code else (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
            current?.let { retire(it, code) }
            runCatching { completion(Result.failure(VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else code))) }
        }
    }

    fun ownsHandle(handle: String) = operation?.hex == handle
    fun owns(id: String, handle: String) = operation?.let { it.id == id && it.hex == handle && it.phase != Phase.RETIRING } == true
    fun presentationReady(id: String, handle: String) = operation?.let {
        it.id == id && it.hex == handle && it.phase == Phase.PRESENTING && it.result != null && activeFailure(it) == null
    } == true
    fun cameraLifetime(handle: String) = operation?.takeIf { it.hex == handle }?.lifetime

    fun adoptCandidate(id: String, lease: AndroidQrLifetimeLease, candidate: ByteArray,
        stopped: UnifiedStoppedTransfer): Result<Adoption> = runCatching {
        scheduler.requireMain()
        if (hasCleanupFault || hasOwner) {
            if (runCatching { cancelNative(lease.lease) }.getOrNull() !in setOf(0, 2, 5)) cleanupFault = true
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val current = Operation(id, lease.lifetime)
        current.handle = lease.lease.copyOf()
        current.hex = current.handle!!.joinToString("") { "%02x".format(it) }
        current.candidate = candidate.copyOf()
        operation = current
        try {
            stopped.claim(current.hex!!)
            activeFailure(current)?.let { throw VaultFailure(it) }
            // The selected address owner never started another camera. This
            // permit belongs to the actually stopped neutral capture only.
            current.phase = Phase.CANDIDATE
            scheduleExpiry(current)
            Adoption(current.hex!!, current.lifetime)
        } catch (failure: Exception) {
            retire(current, (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE)
            throw failure
        }
    }

    fun cancelAndDrain(id: String, completion: (Result<Unit>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null) { completion(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(Unit)); return }
        if (current.id != id) { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return }
        if (current.phase != Phase.RETIRING) retire(current, VaultFailureCode.CANCELLED)
        val cleanup = current.cleanup
        if (cleanup != null) completion(cleanup.map { Unit }) else current.cleanupWaiters.add(completion)
    }
    fun allowsCamera(handle: String): Boolean {
        val current = operation ?: return false
        return current.phase == Phase.SCANNING && current.hex == handle && activeFailure(current) == null
    }

    fun acceptCandidate(handle: String, text: String, completeCamera: () -> Boolean): Boolean {
        scheduler.requireMain()
        val current = operation ?: return false
        if (current.hex != handle || current.phase != Phase.SCANNING) return false
        activeFailure(current)?.let { retire(current, it); return false }
        if (text.length !in 1..128 || text.any { it.code > 127 }) return false
        val bytes = text.toByteArray(Charsets.US_ASCII)
        val status = runCatching { validateCandidate(bytes) }.getOrNull()
        if (status != 0) {
            bytes.fill(0)
            if (status != 1) retire(current, VaultFailureCode.NATIVE)
            return false
        }
        current.candidate = bytes
        current.phase = Phase.COMPLETING
        if (!runCatching(completeCamera).getOrDefault(false)) { retire(current, VaultFailureCode.NATIVE); return false }
        if (operation !== current || current.phase != Phase.COMPLETING) return false
        activeFailure(current)?.let { retire(current, it); return false }
        current.phase = Phase.STOPPING_CAMERA
        return true
    }

    fun cameraStopped(handle: String): Boolean {
        scheduler.requireMain()
        val current = operation ?: return false
        if (current.hex != handle || current.phase != Phase.STOPPING_CAMERA) return false
        activeFailure(current)?.let { retire(current, it); return false }
        current.phase = Phase.CANDIDATE
        return true
    }

    fun verify(id: String, completion: (Result<Map<String, Any>>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || current.id != id) { completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return }
        if (current.phase != Phase.CANDIDATE) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.completion = completion
        activeFailure(current)?.let { retire(current, it); return }
        current.phase = Phase.AUTHORIZING
        try {
            val actionDeadline = current.lifetime.protectedActionDeadline(scheduler.now())
            if (actionDeadline == null) { retire(current, VaultFailureCode.EXPIRED); return }
            coordinator.verifyAddress(current.handle!!, current.candidate!!, actionDeadline) { verified ->
                if (operation !== current || current.phase != Phase.AUTHORIZING) return@verifyAddress
                verified.exceptionOrNull()?.let { retire(current, (it as? VaultFailure)?.code ?: VaultFailureCode.NATIVE); return@verifyAddress }
                activeFailure(current)?.let { retire(current, it); return@verifyAddress }
                current.result = runCatching { VaultAddressVerification.parse(verified.getOrThrow()!!, current.candidate!!) }
                    .getOrElse { retire(current, VaultFailureCode.STORAGE); return@verifyAddress }
                activeFailure(current)?.let { retire(current, it); return@verifyAddress }
                current.candidate?.fill(0); current.candidate = null
                current.phase = Phase.PRESENTING
                val callback = current.completion; current.completion = null
                if (runCatching { callback?.invoke(Result.success(current.result!!.presentation(current.hex!!, networkName()))) }.isFailure) {
                    retire(current, VaultFailureCode.NATIVE)
                }
            }
        } catch (_: Exception) { retire(current, VaultFailureCode.NATIVE) }
    }

    fun cancel(id: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return false
        retire(current, VaultFailureCode.CANCELLED); return true
    }
    fun cancelHandle(handle: String) { scheduler.requireMain(); operation?.takeIf { it.hex == handle }?.let { retire(it, VaultFailureCode.CANCELLED) } }
    fun interrupt() { scheduler.requireMain(); operation?.let { retire(it, VaultFailureCode.CANCELLED) } }
    fun acknowledgeHidden(id: String, completion: (Result<Boolean>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || current.id != id) {
            completion(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(false)); return
        }
        if (current.phase != Phase.RETIRING) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.acknowledgements.add(completion); finishAcknowledged(current)
    }
    private fun activeFailure(current: Operation): VaultFailureCode? = when {
        hasCleanupFault -> VaultFailureCode.STORAGE
        !foreground() -> VaultFailureCode.CANCELLED
        current.lifetime.failure(scheduler.now()) != null -> VaultFailureCode.EXPIRED
        else -> null
    }
    private fun scheduleExpiry(current: Operation) {
        val remaining = current.lifetime.remainingMilliseconds(scheduler.now()) ?: return
        current.timer = scheduler.timeout(remaining.toLong()) {
            if (operation === current) retire(current, VaultFailureCode.EXPIRED)
        }
    }
    private fun retire(current: Operation, reason: VaultFailureCode) {
        if (operation !== current || current.phase == Phase.RETIRING) return
        current.phase = Phase.RETIRING
        if (reason == VaultFailureCode.STORAGE) cleanupFault = true
        current.timer?.close()
        current.result?.close(); current.result = null
        if (runCatching { revoke(current.id) }.isFailure) cleanupFault = true
        current.hex?.let { if (runCatching { clearCamera(it) }.isFailure) cleanupFault = true }
        current.handle?.let { if (runCatching { cancelNative(it) }.getOrNull() !in setOf(0, 2, 5)) cleanupFault = true }
        coordinator.cancel { cleanup ->
            if (cleanup.isFailure) cleanupFault = true
            current.handle?.fill(0); current.handle = null; current.hex = null
            current.candidate?.fill(0); current.candidate = null
            val callback = current.completion; current.completion = null
            val failure = VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else reason)
            runCatching { callback?.invoke(Result.failure(failure)) }
            current.cleanup = if (hasCleanupFault) Result.failure(failure) else Result.success(true)
            current.cleanupWaiters.toList().also { current.cleanupWaiters.clear() }.forEach { waiter ->
                runCatching { waiter(checkNotNull(current.cleanup).map { Unit }) }
            }
            finishAcknowledged(current)
        }
    }
    private fun finishAcknowledged(current: Operation) {
        if (operation !== current || current.acknowledgements.isEmpty()) return
        val cleanup = current.cleanup ?: return
        operation = null
        current.acknowledgements.toList().also { current.acknowledgements.clear() }.forEach { runCatching { it(cleanup) } }
    }
}
