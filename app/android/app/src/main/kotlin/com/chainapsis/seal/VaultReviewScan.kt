package com.chainapsis.seal

internal object VaultReviewScanRequest {
    fun parse(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        return id.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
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
    private enum class Phase { PREPARING, TRANSFERRING, SCANNING, REVIEWING, RETIRING }
    private class Operation(
        val id: String, val deadline: Long,
        var completion: ((Result<String>) -> Unit)?,
    ) {
        @Volatile var phase = Phase.PREPARING
        var handle: ByteArray? = null
        var hex: String? = null
        var timer: AutoCloseable? = null
        var cleanup: Result<Boolean>? = null
        val acknowledgements = mutableListOf<(Result<Boolean>) -> Unit>()
    }

    @Volatile private var operation: Operation? = null
    @Volatile private var cleanupFault = false
    val hasOwner: Boolean get() = operation != null
    val hasCleanupFault: Boolean get() = cleanupFault || coordinator.hasCleanupFault

    fun start(id: String, completion: (Result<String>) -> Unit) {
        scheduler.requireMain()
        val failure = when {
            hasCleanupFault -> VaultFailureCode.STORAGE
            hasOwner || coordinator.isBusy || cameraOccupied() -> VaultFailureCode.BUSY
            !foreground() -> VaultFailureCode.INACTIVE
            else -> null
        }
        if (failure != null) { completion(Result.failure(VaultFailure(failure))); return }
        val current = Operation(id, scheduler.now() + 120_000, completion)
        operation = current
        current.timer = scheduler.timeout(120_000) {
            if (operation === current) retire(current, VaultFailureCode.EXPIRED)
        }
        coordinator.beginReviewScan { result ->
            scheduler.requireMain()
            if (operation !== current || current.phase == Phase.RETIRING) return@beginReviewScan
            result.exceptionOrNull()?.let {
                retire(current, (it as? VaultFailure)?.code ?: VaultFailureCode.NATIVE)
                return@beginReviewScan
            }
            val borrowed = result.getOrNull()
            if (borrowed == null || borrowed.size != 32 || borrowed.all { it == 0.toByte() }) {
                retire(current, VaultFailureCode.NATIVE)
                return@beginReviewScan
            }
            current.handle = borrowed.copyOf()
            current.hex = borrowed.joinToString("") { byte -> "%02x".format(byte) }
            activeFailure(current)?.let { retire(current, it); return@beginReviewScan }
            val registered = runCatching { registerCamera(current.hex!!) }.getOrDefault(false)
            if (!registered) { retire(current, VaultFailureCode.NATIVE); return@beginReviewScan }
            if (operation !== current || current.phase != Phase.PREPARING) return@beginReviewScan
            activeFailure(current)?.let { retire(current, it); return@beginReviewScan }
            current.phase = Phase.TRANSFERRING
            coordinator.transferReviewScan(current.handle!!) { cleanup ->
                if (operation !== current || current.phase == Phase.RETIRING) return@transferReviewScan
                if (cleanup.isFailure) { retire(current, VaultFailureCode.STORAGE); return@transferReviewScan }
                activeFailure(current)?.let { retire(current, it); return@transferReviewScan }
                current.phase = Phase.SCANNING
                val callback = current.completion
                current.completion = null
                if (runCatching { callback?.invoke(Result.success(current.hex!!)) }.isFailure) {
                    retire(current, VaultFailureCode.NATIVE)
                }
            }
        }
    }

    fun allowsCamera(handle: String): Boolean {
        val current = operation ?: return false
        return current.phase == Phase.SCANNING && current.hex == handle &&
            foreground() && scheduler.now() < current.deadline && !hasCleanupFault
    }

    fun completeReview(handle: String, completeCamera: () -> Boolean): Boolean {
        scheduler.requireMain()
        val current = operation ?: return false
        if (current.hex != handle || current.phase != Phase.SCANNING) return false
        activeFailure(current)?.let { retire(current, it); return false }
        if (!runCatching(completeCamera).getOrDefault(false)) {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        if (operation !== current || current.phase != Phase.SCANNING) return false
        // A deadline/fault can change while the registry releases the camera.
        // A rejected final result must immediately retire the remaining owner.
        activeFailure(current)?.let { retire(current, it); return false }
        current.phase = Phase.REVIEWING
        return true
    }

    fun ownsHandle(handle: String): Boolean = operation?.hex == handle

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
        scheduler.now() >= current.deadline -> VaultFailureCode.EXPIRED
        else -> null
    }

    private fun retire(current: Operation, reason: VaultFailureCode) {
        if (operation !== current || current.phase == Phase.RETIRING) return
        current.phase = Phase.RETIRING
        current.timer?.close()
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
