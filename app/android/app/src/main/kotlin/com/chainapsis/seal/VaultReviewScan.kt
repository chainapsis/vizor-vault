package com.chainapsis.seal

internal object VaultReviewScanRequest {
    fun parse(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        return id.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }
}

internal enum class VaultReviewProfile(val wireName: String) {
    ORDINARY("ordinary_v1"),
    MULTIPLE_RECIPIENT_V1("multiple_recipient_v1"),
    INDEPENDENT_TRANSACTION_BATCH_V1("independent_transaction_batch_v1");
}

internal class VaultReviewBinding private constructor(
    private val handle: String,
    private val bytes: ByteArray,
    val profile: VaultReviewProfile,
) : AutoCloseable {
    private var closed = false
    fun matchesHandle(value: String) = !closed && handle == value
    fun matches(other: VaultReviewBinding) = !closed && !other.closed && profile == other.profile && bytes.contentEquals(other.bytes)
    fun <T> withBytes(body: (ByteArray) -> T): T? = if (closed) null else body(bytes)
    override fun close() { closed = true; bytes.fill(0) }

    companion object {
        private val fields = listOf("handle", "requestDigest", "reviewHash", "effectHash")
        fun fromCompleted(
            source: Map<*, *>,
            handle: String,
            profile: VaultReviewProfile = VaultReviewProfile.ORDINARY,
        ): VaultReviewBinding? {
            val bindingFields = if (profile == VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1)
                listOf("handle", "batchDigest", "reviewHash") else fields
            val profileKeys = if (profile == VaultReviewProfile.ORDINARY) emptyList() else listOf("profile")
            if (source.keys != (bindingFields + listOf("ok", "review", "lifetime") + profileKeys).toSet() || source["ok"] != true ||
                (profile != VaultReviewProfile.ORDINARY && source["profile"] != profile.wireName) ||
                source["review"] !is Map<*, *> || !AndroidQrLifetime.validatesChannelValue(source["lifetime"]) ||
                source["handle"] != handle) return null
            return fromFields(source, handle, profile)
        }
        internal fun fromApproval(source: Map<*, *>, profile: VaultReviewProfile): VaultReviewBinding? {
            val handle = source["handle"] as? String ?: return null
            return fromFields(source, handle, profile)
        }
        private fun fromFields(source: Map<*, *>, handle: String, profile: VaultReviewProfile): VaultReviewBinding? {
            val selected = if (profile == VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1)
                listOf("handle", "batchDigest", "reviewHash") else fields
            val values = selected.map { source[it] as? String ?: return null }
            if (values.any { value -> value.length != 64 || value.any { it !in '0'..'9' && it !in 'a'..'f' } }) return null
            val bytes = ByteArray(values.size * 32)
            values.forEachIndexed { field, value ->
                repeat(32) { index -> bytes[field * 32 + index] = value.substring(index * 2, index * 2 + 2).toInt(16).toByte() }
            }
            return VaultReviewBinding(handle, bytes, profile)
        }
    }
}

internal class VaultReviewApproval private constructor(val id: String, val handle: String, val binding: VaultReviewBinding) : AutoCloseable {
    val profile get() = binding.profile
    override fun close() = binding.close()
    companion object {
        fun parse(arguments: Any?, profile: VaultReviewProfile = VaultReviewProfile.ORDINARY): VaultReviewApproval? {
            val source = arguments as? Map<*, *> ?: return null
            val keys = if (profile == VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1)
                setOf("version", "id", "handle", "profile", "batchDigest", "reviewHash")
            else setOf("version", "id", "handle", "requestDigest", "reviewHash", "effectHash")
            if (source.keys != keys || (profile == VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1 && source["profile"] != profile.wireName)) return null
            val id = VaultReviewScanRequest.parse(mapOf("version" to source["version"], "id" to source["id"])) ?: return null
            val binding = VaultReviewBinding.fromApproval(source, profile) ?: return null
            return VaultReviewApproval(id, source["handle"] as String, binding)
        }
    }
}

// Native ownership survives the camera-to-review handoff. The random channel id
// identifies this operation; neither it nor its viewing handle approves a spend.
internal class AndroidVaultReviewScan(
    private val coordinator: AndroidVaultCoordinator,
    private val scheduler: VaultScheduler,
    private val foreground: () -> Boolean,
    private val cameraOccupied: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val cancelNative: (ByteArray) -> Int,
    private val revoke: (String) -> Unit,
) {
    data class Adoption(val handle: String, val lifetime: AndroidQrLifetime)
    private enum class Phase { PREPARING, TRANSFERRING, SCANNING, COMPLETING, REVIEWING, AUTHORIZING, RENDERING, RESPONDED, RETIRING }
    private class Operation(
        val id: String, val lifetime: AndroidQrLifetime, val profile: VaultReviewProfile,
        var completion: ((Result<Adoption>) -> Unit)?,
    ) {
        @Volatile var phase = Phase.PREPARING
        var handle: ByteArray? = null
        var hex: String? = null
        var binding: VaultReviewBinding? = null
        var approvalCompletion: ((Result<ByteArray?>) -> Unit)? = null
        var timer: AutoCloseable? = null
        var cleanup: Result<Boolean>? = null
        val acknowledgements = mutableListOf<(Result<Boolean>) -> Unit>()
    }

    @Volatile private var operation: Operation? = null
    @Volatile private var cleanupFault = false
    val hasOwner: Boolean get() = operation != null
    val hasCleanupFault: Boolean get() = cleanupFault || coordinator.hasCleanupFault

    fun start(
        id: String,
        profile: VaultReviewProfile = VaultReviewProfile.ORDINARY,
        completion: (Result<Adoption>) -> Unit,
    ) {
        scheduler.requireMain()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            hasOwner || coordinator.isBusy || cameraOccupied() -> VaultFailureCode.BUSY
            !foreground() -> VaultFailureCode.INACTIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        val begin: (((Result<AndroidQrLifetimeLease?>) -> Unit) -> Unit) = when (profile) {
            VaultReviewProfile.ORDINARY -> coordinator::beginReviewScan
            VaultReviewProfile.MULTIPLE_RECIPIENT_V1 -> coordinator::beginMultipleRecipientReviewScan
            VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1 -> coordinator::beginIndependentBatchReviewScan
        }
        begin { result ->
            scheduler.requireMain()
            result.exceptionOrNull()?.let {
                completion(Result.failure(it)); return@begin
            }
            val begun = result.getOrNull()
            if (begun == null || begun.lease.size != 32 || begun.lease.all { it == 0.toByte() }) {
                begun?.close()
                completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
                return@begin
            }
            val current = Operation(id, begun.lifetime, profile, completion)
            operation = current
            current.handle = begun.lease
            current.hex = begun.lease.joinToString("") { byte -> "%02x".format(byte) }
            scheduleExpiry(current)
            activeFailure(current)?.let { retire(current, it); return@begin }
            val registered = runCatching { registerCamera(current.hex!!) }.getOrDefault(false)
            if (!registered) { retire(current, VaultFailureCode.NATIVE); return@begin }
            if (operation !== current || current.phase != Phase.PREPARING) return@begin
            activeFailure(current)?.let { retire(current, it); return@begin }
            current.phase = Phase.TRANSFERRING
            coordinator.transferReviewScan(current.handle!!) { cleanup ->
                if (operation !== current || current.phase == Phase.RETIRING) return@transferReviewScan
                if (cleanup.isFailure) { retire(current, VaultFailureCode.STORAGE); return@transferReviewScan }
                activeFailure(current)?.let { retire(current, it); return@transferReviewScan }
                current.phase = Phase.SCANNING
                val callback = current.completion
                current.completion = null
                if (runCatching { callback?.invoke(Result.success(Adoption(current.hex!!, current.lifetime))) }.isFailure) {
                    retire(current, VaultFailureCode.NATIVE)
                }
            }
        }
    }

    fun allowsCamera(handle: String): Boolean {
        val current = operation ?: return false
        return current.phase == Phase.SCANNING && current.hex == handle &&
            foreground() && current.lifetime.failure(scheduler.now()) == null && !hasCleanupFault
    }

    fun cameraLifetime(handle: String) = operation?.takeIf { it.hex == handle }?.lifetime

    fun completeReview(handle: String, binding: VaultReviewBinding, completeCamera: () -> Boolean): Boolean {
        scheduler.requireMain()
        val current = operation
        if (current == null || current.hex != handle || current.phase != Phase.SCANNING) {
            binding.close(); return false
        }
        if (!binding.matchesHandle(handle)) { binding.close(); retire(current, VaultFailureCode.NATIVE); return false }
        activeFailure(current)?.let { binding.close(); retire(current, it); return false }
        current.binding = binding
        current.phase = Phase.COMPLETING
        if (!runCatching(completeCamera).getOrDefault(false)) {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        if (operation !== current || current.phase != Phase.COMPLETING) return false
        // A deadline/fault can change while the registry releases the camera.
        // A rejected final result must immediately retire the remaining owner.
        activeFailure(current)?.let { retire(current, it); return false }
        current.phase = Phase.REVIEWING
        return true
    }

    fun ownsHandle(handle: String): Boolean = operation?.hex == handle

    fun responseLifetime(id: String): AndroidQrLifetime? {
        scheduler.requireMain()
        return operation?.takeIf { it.id == id && it.phase == Phase.RESPONDED }?.lifetime
    }

    fun profileForHandle(handle: String): VaultReviewProfile? =
        operation?.takeIf { it.hex == handle }?.profile

    fun parseTransactionApproval(arguments: Any?): VaultReviewApproval? {
        scheduler.requireMain()
        val source = arguments as? Map<*, *> ?: return null
        val handle = source["handle"] as? String ?: return null
        val profile = profileForHandle(handle) ?: return null
        // The shared transaction route has no caller-selected profile. Bind it
        // to the exact native owner and keep the disjoint batch route explicit.
        return when (profile) {
            VaultReviewProfile.ORDINARY, VaultReviewProfile.MULTIPLE_RECIPIENT_V1 ->
                VaultReviewApproval.parse(arguments, profile)
            VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1 -> null
        }
    }

    // Candidate fields select the exact displayed review; only the retained
    // native binding can enter custody. Every approval is consumed once.
    fun approve(approval: VaultReviewApproval, completion: (Result<ByteArray?>) -> Unit) {
        scheduler.requireMain()
        try {
            val current = operation
            if (current == null || current.id != approval.id || current.hex != approval.handle || current.profile != approval.profile) {
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED))); return
            }
            if (current.phase != Phase.REVIEWING) {
                completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
            }
            current.approvalCompletion = completion
            activeFailure(current)?.let { retire(current, it); return }
            val binding = current.binding
            if (binding == null || !binding.matches(approval.binding)) { retire(current, VaultFailureCode.NATIVE); return }
            current.phase = Phase.AUTHORIZING
            val actionDeadline = current.lifetime.protectedActionDeadline(scheduler.now())
            if (actionDeadline == null) { retire(current, VaultFailureCode.EXPIRED); return }
            binding.withBytes { authoritative ->
                val finish: (ByteArray, Long, (Result<Unit>) -> Unit) -> Unit =
                    if (current.profile == VaultReviewProfile.INDEPENDENT_TRANSACTION_BATCH_V1) {
                        coordinator::finishIndependentBatch
                    } else {
                        coordinator::finishSigning
                    }
                finish(authoritative, actionDeadline) finishCallback@{ signed ->
                if (operation !== current || current.phase != Phase.AUTHORIZING) return@finishCallback
                signed.exceptionOrNull()?.let {
                    retire(current, (it as? VaultFailure)?.code ?: VaultFailureCode.NATIVE); return@finishCallback
                }
                activeFailure(current)?.let { retire(current, it); return@finishCallback }
                current.phase = Phase.RENDERING
                coordinator.renderSigningResponse { rendered ->
                    if (operation !== current || current.phase != Phase.RENDERING) return@renderSigningResponse
                    val failure = activeFailure(current) ?: rendered.exceptionOrNull()?.let {
                        (it as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
                    }
                    if (failure != null) { retire(current, failure); return@renderSigningResponse }
                    val display = rendered.getOrNull()
                    if (display == null || display.size !in 1..96 * 1024) { retire(current, VaultFailureCode.NATIVE); return@renderSigningResponse }
                    current.phase = Phase.RESPONDED
                    val callback = current.approvalCompletion
                    current.approvalCompletion = null
                    if (runCatching { callback?.invoke(Result.success(display)) }.isFailure) retire(current, VaultFailureCode.NATIVE)
                }
                }
            } ?: retire(current, VaultFailureCode.NATIVE)
        } finally { approval.close() }
    }

    fun cancel(id: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return false
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    fun acknowledgeHidden(id: String, completion: (Result<Boolean>) -> Unit) {
        scheduler.requireMain()
        val current = operation
        if (current == null || current.id != id) {
            completion(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(false))
            return
        }
        if (current.phase != Phase.RETIRING) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
        }
        current.acknowledgements.add(completion)
        finishAcknowledged(current)
    }

    fun interrupt() {
        scheduler.requireMain()
        operation?.let { retire(it, VaultFailureCode.CANCELLED) }
    }

    fun cancelHandle(handle: String) {
        scheduler.requireMain()
        operation?.takeIf { it.hex == handle }?.let { retire(it, VaultFailureCode.CANCELLED) }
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
        current.timer?.close()
        current.binding?.close()
        current.binding = null
        if (runCatching { revoke(current.id) }.isFailure) cleanupFault = true
        current.hex?.let { if (runCatching { clearCamera(it) }.isFailure) cleanupFault = true }
        current.handle?.let { handle ->
            val status = runCatching { cancelNative(handle) }.getOrNull()
            if (status !in setOf(0, 2, 5)) cleanupFault = true
        }
        // Before adoption reaches main, the protected Read still owns the exact
        // late handle. Await its serial-worker cleanup even on lifecycle loss.
        coordinator.cancel { cleanup ->
            if (cleanup.isFailure) cleanupFault = true
            current.handle?.fill(0)
            current.handle = null
            current.hex = null
            val callback = current.completion
            current.completion = null
            val failure = VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else reason)
            runCatching { callback?.invoke(Result.failure(failure)) }
            val approved = current.approvalCompletion
            current.approvalCompletion = null
            runCatching { approved?.invoke(Result.failure(failure)) }
            current.cleanup = if (hasCleanupFault) Result.failure(failure) else Result.success(true)
            finishAcknowledged(current)
        }
    }

    private fun finishAcknowledged(current: Operation) {
        if (operation !== current || current.acknowledgements.isEmpty()) return
        val cleanup = current.cleanup ?: return
        operation = null
        current.acknowledgements.toList().also { current.acknowledgements.clear() }.forEach { callback ->
            runCatching { callback(cleanup) }
        }
    }
}
