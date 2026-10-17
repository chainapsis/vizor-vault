package com.chainapsis.seal

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.Locale

internal data class SharedSpendScanProgress(
    val complete: Boolean,
    val uniqueFragments: Int,
    val expectedFragments: Int,
    val remainingMs: Int,
)

internal data class SharedSpendResponse(val displayId: String, val frameCount: Int, val remainingMs: Int)
private data class SharedSpendPhase(val value: Int, val remainingMs: Int)

internal class SharedSpendBinding private constructor(
    private val encoded: ByteArray,
) : AutoCloseable {
    val handleHex get() = encoded.copyOfRange(0, 32).hex()

    fun matches(value: Map<*, *>): Boolean {
        if (value.keys != FIELD_NAMES.toSet()) return false
        val candidate = ByteArray(BYTES)
        return try {
            FIELD_NAMES.forEachIndexed { index, name ->
                val hex = value[name] as? String ?: return false
                if (!hex.decodeLowerHex(candidate, index * 32)) return false
            }
            encoded.contentEquals(candidate)
        } finally {
            candidate.fill(0)
        }
    }

    fun channelValue(): Map<String, String> = FIELD_NAMES.mapIndexed { index, name ->
        name to encoded.copyOfRange(index * 32, index * 32 + 32).hex()
    }.toMap()

    fun <T> withBytes(body: (ByteArray) -> T): T = body(encoded)

    override fun close() = encoded.fill(0)

    companion object {
        const val BYTES = 7 * 32
        val FIELD_NAMES = listOf(
            "handle", "requestId", "requestDigest", "accountCommitment",
            "reviewHash", "effectHash", "shieldedSighash",
        )

        fun parse(bytes: ByteArray): SharedSpendBinding? =
            bytes.takeIf { it.size == BYTES && it.any { byte -> byte != 0.toByte() } }
                ?.let { SharedSpendBinding(it.copyOf()) }
    }
}

internal data class SharedSpendReview(
    val binding: SharedSpendBinding,
    val review: Map<String, Any?>,
)

internal data class SharedSpendFrame(
    val index: Int,
    val count: Int,
    val size: Int,
    val modules: String,
)

internal interface SharedSpendNative {
    fun beginScan(): ByteArray
    fun scanFrame(handle: ByteArray, fragment: ByteArray): ByteArray
    fun cameraStopped(handle: ByteArray): Int
    fun phase(token: ByteArray): ByteArray
    fun begin(binding: ByteArray): ByteArray
    fun status(lease: ByteArray): Int
    fun abort(lease: ByteArray): Int
    fun cancelHandle(handle: ByteArray): Int
    fun render(lease: ByteArray, response: ByteArray): ByteArray
}

internal object DirectSharedSpendNative : SharedSpendNative {
    override fun beginScan() = NativeBridge.spendScanBegin()
    override fun scanFrame(handle: ByteArray, fragment: ByteArray) = NativeBridge.spendScanFrame(handle, fragment)
    override fun cameraStopped(handle: ByteArray) = NativeBridge.spendCameraStopped(handle)
    override fun phase(token: ByteArray) = NativeBridge.spendPhase(token)
    override fun begin(binding: ByteArray) = NativeBridge.spendBegin(binding)
    override fun status(lease: ByteArray) = NativeBridge.spendStatus(lease)
    override fun abort(lease: ByteArray) = NativeBridge.spendAbort(lease)
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
    override fun render(lease: ByteArray, response: ByteArray) = NativeBridge.spendRenderResponse(lease, response)
}

/** The storage owner implements this without exposing decrypted bytes. */
internal interface SharedSpendProtectedAccess {
    fun review(handle: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit)
    fun finish(lease: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit)
    fun cancel(completion: ((Result<Unit>) -> Unit)? = null)
}

internal class AndroidSharedSpendCoordinator(
    private val scheduler: VaultScheduler,
    private val native: SharedSpendNative,
    private val protected: SharedSpendProtectedAccess,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val event: (Map<String, Any?>) -> Unit,
    private val reviewDecoder: (ByteArray) -> SharedSpendReview? = ::parseSharedSpendReview,
    private val displayDecoder: (ByteArray) -> List<SharedSpendFrame>? = ::parseSharedSpendDisplay,
) {
    private enum class Phase { SCANNING, CAPTURE_STOPPING, CAPTURE_STOPPED, REVIEW_AUTH, REVIEW, SIGN_AUTH, RESPONSE, RETIRING }
    private class Operation(val id: String, val handle: ByteArray, var deadline: Long) {
        var phase = Phase.SCANNING
        var binding: SharedSpendBinding? = null
        var lease: ByteArray? = null
        var displayId: String? = null
        var frames: List<SharedSpendFrame>? = null
        var timer: AutoCloseable? = null
        val cleanupWaiters = mutableListOf<(Result<Boolean>) -> Unit>()
    }

    private var operation: Operation? = null
    private var cleanupFault = false
    val hasOwner get() = synchronized(this) { operation != null }
    val hasCleanupFault get() = synchronized(this) { cleanupFault }

    @Synchronized fun start(id: String): Result<Pair<String, Int>> {
        scheduler.requireMain()
        if (cleanupFault) return Result.failure(VaultFailure(VaultFailureCode.STORAGE))
        if (operation != null) return Result.failure(VaultFailure(VaultFailureCode.BUSY))
        if (!foreground()) return Result.failure(VaultFailure(VaultFailureCode.INACTIVE))
        val packet = runCatching { native.beginScan() }.getOrElse {
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        val parsed = parseScanPacket(packet, expectedHandle = null)
        packet.fill(0)
        if (parsed == null || parsed.first.complete) return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        val handle = parsed.second
        val hex = handle.hex()
        if (!runCatching { registerCamera(hex) }.getOrDefault(false)) {
            native.cancelHandle(handle)
            handle.fill(0)
            return Result.failure(VaultFailure(VaultFailureCode.BUSY))
        }
        val current = Operation(id, handle, scheduler.now() + SCAN_TIMEOUT)
        operation = current
        arm(current, SCAN_TIMEOUT)
        val phase = nativePhase(handle, 1) ?: run {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        return Result.success(hex to phase.remainingMs)
    }

    @Synchronized fun allowsCamera(handle: String): Boolean {
        val current = operation ?: return false
        return current.phase == Phase.SCANNING && current.handle.hex() == handle && active(current) == null
    }

    @Synchronized fun scanFrame(handle: String, fragment: ByteArray): Result<SharedSpendScanProgress> {
        val current = operation
            ?.takeIf { it.phase == Phase.SCANNING && it.handle.hex() == handle }
            ?: return Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
        active(current)?.let { retire(current, it); return Result.failure(VaultFailure(it)) }
        val packet = runCatching { native.scanFrame(current.handle, fragment) }.getOrElse {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        active(current)?.let {
            packet.fill(0)
            retire(current, it)
            return Result.failure(VaultFailure(it))
        }
        if (isCanonicalResourceLimitPacket(packet)) {
            packet.fill(0)
            retire(current, VaultFailureCode.RESOURCE_LIMIT)
            return Result.failure(VaultFailure(VaultFailureCode.RESOURCE_LIMIT))
        }
        val parsed = parseScanPacket(packet, current.handle)
        packet.fill(0)
        if (parsed == null) {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        val phase = nativePhase(current.handle, if (parsed.first.complete) 2 else 1)
        if (phase == null) {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        val progress = parsed.first.copy(remainingMs = phase.remainingMs)
        if (progress.complete) current.phase = Phase.CAPTURE_STOPPING
        else emit(current, "scanProgress", mapOf(
            "uniqueFragments" to progress.uniqueFragments,
            "expectedFragments" to progress.expectedFragments,
            "remainingMs" to progress.remainingMs,
        ))
        return Result.success(progress)
    }

    @Synchronized fun awaitingCaptureStop(handle: String): Boolean =
        operation?.let { it.phase == Phase.CAPTURE_STOPPING && it.handle.hex() == handle } == true

    /** Allows delivery of the one terminal scan response without reopening
     * admission for another camera frame. */
    @Synchronized fun allowsTerminalResponse(handle: String): Boolean {
        val current = operation ?: return false
        return current.phase == Phase.CAPTURE_STOPPING && current.handle.hex() == handle &&
            active(current) == null
    }

    @Synchronized fun cameraStopped(handle: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf {
            it.phase == Phase.CAPTURE_STOPPING && it.handle.hex() == handle
        } ?: return false
        active(current)?.let { retire(current, it); return false }
        if (native.cameraStopped(current.handle) != 0) {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        clearCamera(handle)
        current.phase = Phase.CAPTURE_STOPPED
        current.deadline = scheduler.now() + REVIEW_TIMEOUT
        arm(current, REVIEW_TIMEOUT)
        val phase = nativePhase(current.handle, 3) ?: run {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        emit(current, "scanReady", mapOf("handle" to handle, "remainingMs" to phase.remainingMs))
        return true
    }

    @Synchronized fun acknowledgeCaptureHidden(id: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id && it.phase == Phase.CAPTURE_STOPPED } ?: return false
        active(current)?.let { retire(current, it); return false }
        current.phase = Phase.REVIEW_AUTH
        current.deadline = scheduler.now() + REVIEW_TIMEOUT
        arm(current, REVIEW_TIMEOUT)
        protected.review(current.handle.copyOf(), current.deadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.REVIEW_AUTH) {
                    result.getOrNull()?.fill(0)
                    return@synchronized
                }
                val failure = active(current) ?: result.exceptionOrNull()?.let(::failureCode)
                if (failure != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, failure)
                    return@synchronized
                }
                val review = result.getOrNull()?.let(reviewDecoder)
                result.getOrNull()?.fill(0)
                if (review == null || review.binding.handleHex != current.handle.hex()) {
                    review?.binding?.close()
                    retire(current, VaultFailureCode.NATIVE)
                    return@synchronized
                }
                current.binding = review.binding
                current.phase = Phase.REVIEW
                val phase = nativePhase(current.handle, 5)
                if (phase == null) {
                    review.binding.close()
                    current.binding = null
                    retire(current, VaultFailureCode.NATIVE)
                    return@synchronized
                }
                emit(current, "review", mapOf(
                    "binding" to review.binding.channelValue(),
                    "review" to review.review,
                    "remainingMs" to phase.remainingMs,
                ))
            }
        }
        return operation === current && current.phase in setOf(Phase.REVIEW_AUTH, Phase.REVIEW)
    }

    @Synchronized fun finish(id: String, binding: Map<*, *>, completion: (Result<SharedSpendResponse>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id && it.phase == Phase.REVIEW }
        val held = current?.binding
        if (current == null || held == null || !held.matches(binding)) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        active(current)?.let { retire(current, it); completion(Result.failure(VaultFailure(it))); return }
        val packet = held.withBytes(native::begin)
        val lease = consumeFixedPacket(packet, 32)
        if (lease == null) {
            retire(current, VaultFailureCode.NATIVE)
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
            return
        }
        current.lease = lease
        current.phase = Phase.SIGN_AUTH
        current.deadline = scheduler.now() + AUTH_TIMEOUT
        arm(current, AUTH_TIMEOUT)
        protected.finish(lease.copyOf(), current.deadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.SIGN_AUTH) {
                    result.getOrNull()?.fill(0)
                    completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    return@synchronized
                }
                val failure = active(current) ?: result.exceptionOrNull()?.let(::failureCode)
                if (failure != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, failure)
                    completion(Result.failure(VaultFailure(failure)))
                    return@synchronized
                }
                val response = result.getOrThrow()
                val rendered = try { consumeVariablePacket(native.render(lease, response), MAX_DISPLAY_BYTES) }
                    finally { response.fill(0) }
                val frames = rendered?.let(displayDecoder)
                rendered?.fill(0)
                if (frames == null) {
                    retire(current, VaultFailureCode.NATIVE)
                    completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
                    return@synchronized
                }
                current.frames = frames
                current.displayId = randomId()
                current.phase = Phase.RESPONSE
                current.deadline = scheduler.now() + RESPONSE_TIMEOUT
                arm(current, RESPONSE_TIMEOUT)
                val phase = nativePhase(lease, 8)
                if (phase == null) {
                    retire(current, VaultFailureCode.NATIVE)
                    completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
                    return@synchronized
                }
                completion(Result.success(SharedSpendResponse(current.displayId!!, frames.size, phase.remainingMs)))
            }
        }
    }

    @Synchronized fun frame(id: String, displayId: String, index: Int): SharedSpendFrame? =
        operation?.takeIf {
            it.id == id && it.phase == Phase.RESPONSE && it.displayId == displayId && active(it) == null
        }?.frames?.getOrNull(index)

    @Synchronized fun displayId(id: String): String? =
        operation?.takeIf { it.id == id }?.displayId

    @Synchronized fun matchesDisplay(id: String, displayId: String?): Boolean {
        val current = operation?.takeIf { it.id == id } ?: return false
        return current.displayId?.let { it == displayId } ?: (displayId == null)
    }

    @Synchronized fun cancel(id: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return false
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    @Synchronized fun cancelHandle(handle: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.handle.hex() == handle } ?: return false
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    @Synchronized fun rejectResourceLimit(handle: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.handle.hex() == handle && it.phase == Phase.SCANNING }
            ?: return false
        active(current)?.let { retire(current, it); return false }
        if (nativePhase(current.handle, 1) == null) return false
        retire(current, VaultFailureCode.RESOURCE_LIMIT)
        return true
    }

    @Synchronized fun acknowledgeHidden(
        id: String,
        displayId: String?,
        completion: (Result<Boolean>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id }
        if (current == null) {
            completion(if (cleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(false))
            return false
        }
        if (!(current.displayId?.let { it == displayId } ?: (displayId == null))) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return false
        }
        current.cleanupWaiters.add(completion)
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    @Synchronized fun interrupt() {
        scheduler.requireMain()
        operation?.let { retire(it, VaultFailureCode.CANCELLED) }
    }

    private fun arm(current: Operation, timeout: Long) {
        current.timer?.close()
        current.timer = scheduler.timeout(timeout) {
            synchronized(this) { if (operation === current) retire(current, VaultFailureCode.EXPIRED) }
        }
    }

    private fun active(current: Operation): VaultFailureCode? = when {
        cleanupFault -> VaultFailureCode.STORAGE
        !foreground() -> VaultFailureCode.CANCELLED
        scheduler.now() >= current.deadline -> VaultFailureCode.EXPIRED
        else -> null
    }

    private fun retire(current: Operation, reason: VaultFailureCode) {
        if (operation !== current || current.phase == Phase.RETIRING) return
        current.phase = Phase.RETIRING
        current.timer?.close()
        // Scan failures can arrive on CameraX's analyzer. Revoke the exact
        // native owner immediately on that worker, then move camera/UI and
        // protected-storage cleanup to the main thread.
        val hasLease = current.lease != null
        val nativeStatus = runCatching {
            current.lease?.let(native::abort) ?: native.cancelHandle(current.handle)
        }.getOrNull()
        val accepted = if (hasLease) setOf(0, 5, 6) else setOf(0, 2, 5)
        if (nativeStatus !in accepted) cleanupFault = true
        scheduler.main {
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.RETIRING) return@synchronized
                runCatching { clearCamera(current.handle.hex()) }.onFailure { cleanupFault = true }
                runCatching {
                    protected.cancel { cleanup -> completeRetirement(current, reason, cleanup) }
                }.onFailure { failure ->
                    completeRetirement(current, reason, Result.failure(failure))
                }
            }
        }
    }

    private fun completeRetirement(
        current: Operation,
        reason: VaultFailureCode,
        cleanup: Result<Unit>,
    ) {
        scheduler.requireMain()
        synchronized(this) {
            if (operation !== current || current.phase != Phase.RETIRING) return
            if (cleanup.isFailure) cleanupFault = true
            current.binding?.close()
            current.lease?.fill(0)
            current.handle.fill(0)
            current.frames = null
            operation = null
            if (reason != VaultFailureCode.CANCELLED) {
                emit(current, "error", mapOf("code" to reason.name.lowercase(Locale.ROOT)))
            } else {
                emit(current, "revoked", emptyMap())
            }
            val result = if (cleanupFault) {
                Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            } else {
                Result.success(true)
            }
            current.cleanupWaiters.toList().forEach { runCatching { it(result) } }
            current.cleanupWaiters.clear()
        }
    }

    private fun emit(current: Operation, phase: String, result: Map<String, Any?>) = event(mapOf(
        "version" to 1,
        "kind" to "sharedSpend",
        "id" to current.id,
        "phase" to phase,
        "result" to result,
    ))

    private fun parseScanPacket(packet: ByteArray, expectedHandle: ByteArray?): Pair<SharedSpendScanProgress, ByteArray>? {
        if (packet.size != 44) return null
        val source = ByteBuffer.wrap(packet)
        val status = source.int
        val handle = ByteArray(32).also(source::get)
        val unique = source.int
        val expected = source.int
        if (handle.all { it == 0.toByte() } || (expectedHandle != null && !handle.contentEquals(expectedHandle)) ||
            unique < 0 || expected < 0 || status !in setOf(0, 4)) {
            handle.fill(0)
            return null
        }
        return SharedSpendScanProgress(status == 0 && expectedHandle != null, unique, expected, 0) to handle
    }

    private fun isCanonicalResourceLimitPacket(packet: ByteArray): Boolean {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        if (source.int != 13) return false
        if ((4 until 36).any { packet[it] != 0.toByte() }) return false
        source.position(36)
        return source.int == 0 && source.int == 0
    }

    private fun consumeFixedPacket(packet: ByteArray, size: Int): ByteArray? = try {
        if (packet.size != 4 + size || ByteBuffer.wrap(packet).int != 0) null
        else packet.copyOfRange(4, packet.size).takeIf { it.any { byte -> byte != 0.toByte() } }
    } finally { packet.fill(0) }

    private fun consumeVariablePacket(packet: ByteArray, maximum: Int): ByteArray? = try {
        if (packet.size !in 5..(4 + maximum) || ByteBuffer.wrap(packet).int != 0) null
        else packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }

    private fun nativePhase(token: ByteArray, expected: Int): SharedSpendPhase? {
        val packet = runCatching { native.phase(token) }.getOrNull() ?: return null
        return try {
            if (packet.size != 12) return null
            val source = ByteBuffer.wrap(packet)
            if (source.int != 0) return null
            val phase = source.int
            val remaining = source.int
            if (phase != expected || remaining <= 0) null else SharedSpendPhase(phase, remaining)
        } finally { packet.fill(0) }
    }

    private fun failureCode(error: Throwable): VaultFailureCode =
        (error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE

    companion object {
        private const val SCAN_TIMEOUT = 120_000L
        private const val REVIEW_TIMEOUT = 300_000L
        private const val AUTH_TIMEOUT = 120_000L
        private const val RESPONSE_TIMEOUT = 120_000L
        private const val MAX_DISPLAY_BYTES = 192 * 1024
        private fun randomId(): String = ByteArray(32).also(SecureRandom()::nextBytes).hex()
    }
}

private val SHARED_SPEND_REVIEW_FIELDS = setOf(
    "schema_version", "request_id", "request_digest", "review_hash", "network",
    "account_commitment", "transaction_version", "consensus_branch_id", "expiry_height",
    "scope", "effect_hash", "shielded_sighash", "inputs", "outputs", "pool_balances",
    "fee_zat", "conventional_fee_zat", "fee_overpay_zat", "external_payment_zat",
    "external_debit_zat", "required_signatures", "action_counts", "resource_usage",
)

private fun parseSharedSpendReview(packet: ByteArray): SharedSpendReview? {
    if (packet.size !in (SharedSpendBinding.BYTES + 2)..(SharedSpendBinding.BYTES + 128 * 1024)) return null
    val binding = SharedSpendBinding.parse(packet.copyOfRange(0, SharedSpendBinding.BYTES)) ?: return null
    val json = packet.copyOfRange(SharedSpendBinding.BYTES, packet.size)
    var accepted = false
    return try {
        val objectValue = JSONObject(json.toString(Charsets.UTF_8))
        if (objectValue.keys().asSequence().toSet() != SHARED_SPEND_REVIEW_FIELDS) return null
        val mapped = objectValue.toMap() ?: return null
        if (!validateSharedSpendReview(mapped)) return null
        val identities = mapOf(
            "request_id" to "requestId", "request_digest" to "requestDigest",
            "account_commitment" to "accountCommitment", "review_hash" to "reviewHash",
            "effect_hash" to "effectHash", "shielded_sighash" to "shieldedSighash",
        )
        val bindingMap = binding.channelValue()
        if (identities.any { (jsonName, bindingName) -> mapped[jsonName] != bindingMap[bindingName] }) return null
        accepted = true
        SharedSpendReview(binding, mapped)
    } catch (_: Exception) {
        null
    } finally {
        if (!accepted) binding.close()
        json.fill(0)
    }
}

private fun validateSharedSpendReview(value: Map<String, Any?>): Boolean {
    fun Map<String, Any?>.exact(vararg names: String) = keys == names.toSet()
    fun Any?.uint() = (this is Int && this >= 0) || (this is Long && this >= 0)
    fun Any?.hex(bytes: Int? = null): Boolean = this is String && length % 2 == 0 &&
        (bytes == null || length == bytes * 2) && all { it in '0'..'9' || it in 'a'..'f' }
    fun objects(name: String): List<Map<String, Any?>>? = (value[name] as? List<*>)?.map {
        @Suppress("UNCHECKED_CAST")
        it as? Map<String, Any?> ?: return null
    }
    if (value["schema_version"] != 2 || value["network"] !in setOf("mainnet", "testnet") ||
        value["transaction_version"] !in setOf(5, 6) || !(value["consensus_branch_id"].uint()) ||
        !(value["expiry_height"].uint()) || !(value["fee_zat"].uint()) ||
        !(value["conventional_fee_zat"].uint()) || !(value["fee_overpay_zat"].uint()) ||
        !(value["external_payment_zat"].uint()) || !(value["external_debit_zat"].uint()) ||
        !value["request_id"].hex(32) || !value["request_digest"].hex(32) ||
        !value["review_hash"].hex(32) || !value["account_commitment"].hex(32) ||
        !value["effect_hash"].hex(32) || !value["shielded_sighash"].hex(32)) return false
    @Suppress("UNCHECKED_CAST")
    val scope = value["scope"] as? Map<String, Any?> ?: return false
    if (!scope.exact("kind") || scope["kind"] != "single") return false
    val pools = setOf("transparent", "sapling", "orchard", "ironwood")
    val inputs = objects("inputs") ?: return false
    if (inputs.any { item -> !item.exact("pool", "action_index", "value_zat", "nullifier", "randomized_key", "authorization") ||
            item["pool"] !in pools || !item["action_index"].uint() || !item["value_zat"].uint() ||
            !item["nullifier"].hex(32) || !item["randomized_key"].hex(32) ||
            item["authorization"] !in setOf("required", "preauthorized_dummy") }) return false
    val outputs = objects("outputs") ?: return false
    if (outputs.any { item -> !item.exact("pool", "action_index", "role", "address_kind", "receiver_kind", "address", "receiver_hex", "amount_zat", "memo_hex", "memo_kind") ||
            item["pool"] !in pools || !item["action_index"].uint() || !item["amount_zat"].uint() ||
            item["role"] !in setOf("external_payment", "owned_external_payment", "owned_internal") ||
            item["address_kind"] !in setOf("unified", "sapling", "transparent", "tex") ||
            item["receiver_kind"] !in setOf("transparent", "sapling", "orchard") ||
            (item["address"] as? String).isNullOrEmpty() || (item["receiver_hex"] as? String).isNullOrEmpty() ||
            !item["receiver_hex"].hex() ||
            (item["memo_hex"] != null && !item["memo_hex"].hex()) ||
            item["memo_kind"] !in setOf("none", "empty", "text", "arbitrary") }) return false
    val balances = objects("pool_balances") ?: return false
    if (balances.any { item -> !item.exact("pool", "input_zat", "output_zat", "net_zat") ||
            item["pool"] !in pools || !item["input_zat"].uint() || !item["output_zat"].uint() ||
            item["net_zat"] !is Int && item["net_zat"] !is Long }) return false
    val signatures = objects("required_signatures") ?: return false
    if (signatures.any { item -> !item.exact("pool", "action_index") || item["pool"] !in pools || !item["action_index"].uint() }) return false
    val actions = objects("action_counts") ?: return false
    if (actions.any { item -> !item.exact("pool", "actions") || item["pool"] !in pools || !item["actions"].uint() }) return false
    @Suppress("UNCHECKED_CAST")
    val resources = value["resource_usage"] as? Map<String, Any?> ?: return false
    return resources.exact("signer_pczt_bytes", "total_actions", "required_signatures", "review_cbor_bytes") &&
        resources.values.all { it.uint() }
}

private val SHARED_SPEND_DISPLAY_FIELDS = setOf(
    "ok", "kind", "protocolVersion", "requestId", "accountCommitment", "requestDigest",
    "reviewHash", "effectHash", "frames",
)

private fun parseSharedSpendDisplay(bytes: ByteArray): List<SharedSpendFrame>? = try {
    val root = JSONObject(bytes.toString(Charsets.UTF_8))
    if (root.keys().asSequence().toSet() != SHARED_SPEND_DISPLAY_FIELDS || root.optBoolean("ok") != true ||
        root.optString("kind") != "signingResponse" || root.optInt("protocolVersion") != 1) return null
    val values = root.optJSONArray("frames") ?: return null
    if (values.length() !in 1..12) return null
    List(values.length()) { index ->
        val frame = values.optJSONObject(index) ?: return null
        if (frame.keys().asSequence().toSet() != setOf("size", "modules")) return null
        val size = frame.optInt("size", 0)
        val modules = frame.optString("modules")
        if (size !in 21..117 || size % 4 != 1 || modules.length != size * size ||
            modules.any { it != '0' && it != '1' }) return null
        SharedSpendFrame(index, values.length(), size, modules)
    }
} catch (_: Exception) { null }

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

private fun String.decodeLowerHex(destination: ByteArray, offset: Int): Boolean {
    if (length != 64 || any { it !in '0'..'9' && it !in 'a'..'f' }) return false
    repeat(32) { index -> destination[offset + index] = substring(index * 2, index * 2 + 2).toInt(16).toByte() }
    return true
}

private fun JSONObject.toMap(): Map<String, Any?>? = keys().asSequence().associateWith { key ->
    when (val value = get(key)) {
        JSONObject.NULL -> null
        is JSONObject -> value.toMap() ?: return null
        is JSONArray -> value.toList() ?: return null
        is String, is Int, is Long, is Boolean -> value
        else -> return null
    }
}

private fun JSONArray.toList(): List<Any?>? = List(length()) { index ->
    when (val value = get(index)) {
        JSONObject.NULL -> null
        is JSONObject -> value.toMap() ?: return null
        is JSONArray -> value.toList() ?: return null
        is String, is Int, is Long, is Boolean -> value
        else -> return null
    }
}
