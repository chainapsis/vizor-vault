package com.chainapsis.seal

internal enum class CameraPurpose { REQUEST_REVIEW, RECEIVE_ADDRESS, SHARED_SPEND, UNIFIED }

internal data class CameraAdmission(
    val token: Long,
    val viewId: Int,
    val handle: String,
    val generation: Long,
    val purpose: CameraPurpose,
)

internal enum class CameraStopEvidence { CLOSED, NEVER_STARTED }

internal class CameraAdmissionRegistry {
    private data class Entry(
        val admission: CameraAdmission,
        var consumer: CameraAdmission = admission,
        var record: ScanCaptureRecord? = null,
        var revoked: Boolean = false,
        var close: (() -> Unit)? = null,
        var stop: (((Result<CameraStopEvidence>) -> Unit) -> Unit)? = null,
        var freeze: (() -> Boolean)? = null,
        var stopping: Boolean = false,
        var stopped: Result<UnifiedCaptureStop>? = null,
        val stopWaiters: MutableList<(Result<UnifiedCaptureStop>) -> Unit> = mutableListOf(),
    )

    private val lock = Any()
    private var generation = 0L
    private var nextToken = 1L
    private var scanHandle: String? = null
    private var purpose = CameraPurpose.REQUEST_REVIEW
    private var entry: Entry? = null

    val hasOwner: Boolean get() = synchronized(lock) { scanHandle != null || entry != null }

    fun beginScan(handle: String, purpose: CameraPurpose): Boolean =
        synchronized(lock) {
            if (!CameraFramePolicy.isValidHandle(handle) || scanHandle != null || entry != null) {
                return@synchronized false
            }
            scanHandle = handle
            this.purpose = purpose
            true
        }

    fun reserve(viewId: Int, handle: String): CameraAdmission? =
        synchronized(lock) {
            if (scanHandle != handle || entry != null || !CameraFramePolicy.isValidHandle(handle)) {
                return@synchronized null
            }
            if (generation == Long.MAX_VALUE || nextToken == Long.MAX_VALUE) return@synchronized null
            generation++
            val admission = CameraAdmission(nextToken++, viewId, handle, generation, purpose)
            entry = Entry(admission)
            admission
        }

    fun attach(admission: CameraAdmission, close: () -> Unit): Boolean = attach(admission, close, null)

    fun attach(admission: CameraAdmission, close: () -> Unit,
        stop: (((Result<CameraStopEvidence>) -> Unit) -> Unit)?, freeze: (() -> Boolean)? = null): Boolean =
        synchronized(lock) {
            val current = entry ?: return@synchronized false
            if (current.admission != admission || admission.generation != generation) {
                return@synchronized false
            }
            current.close = close
            current.stop = stop
            current.freeze = freeze
            true
        }

    fun isActive(admission: CameraAdmission): Boolean =
        synchronized(lock) {
            admission.generation == generation && entry?.let { !it.revoked && it.consumer == admission } == true
        }

    fun associateRecord(physical: CameraAdmission, record: ScanCaptureRecord): Boolean = synchronized(lock) {
        val current = entry ?: return@synchronized false
        if (current.admission != physical || record.source.admission != physical || current.record != null || current.revoked ||
            current.stopping || current.stopped != null) return@synchronized false
        current.record = record
        true
    }

    fun currentConsumer(physical: CameraAdmission): CameraAdmission? = synchronized(lock) {
        entry?.takeIf { it.admission == physical && !it.revoked }?.consumer
    }

    fun recordFor(physical: CameraAdmission): ScanCaptureRecord? = synchronized(lock) {
        entry?.takeIf { it.admission == physical || it.consumer == physical }?.record
    }

    /** Changes the logical sink, never the physical view, use cases or capture generation. */
    fun transferConsumer(physical: CameraAdmission, selectedHandle: String): CameraAdmission? = synchronized(lock) {
        val current = entry ?: return@synchronized null
        if (current.admission != physical || current.revoked || current.stopping || current.stopped != null || current.consumer != physical ||
            current.record?.selectedBinding?.handle != selectedHandle || physical.purpose != CameraPurpose.UNIFIED) return@synchronized null
        physical.copy(handle = selectedHandle, purpose = CameraPurpose.SHARED_SPEND).also {
            current.consumer = it; scanHandle = selectedHandle; purpose = it.purpose
        }
    }

    fun complete(admission: CameraAdmission): Boolean =
        synchronized(lock) {
            val current = entry
            if (current == null || current.admission != admission && current.consumer != admission ||
                current.record?.let { !it.presentationReleased } == true ||
                current.record == null && admission.generation != generation) {
                return@synchronized false
            }
            entry = null
            scanHandle = null
            true
        }

    /** Ends logical intake but retains the physical slot through real stop and hidden ACK. */
    fun completeIntake(admission: CameraAdmission): Boolean = synchronized(lock) {
        val current = entry ?: return@synchronized false
        if (current.consumer != admission || current.revoked || current.record?.hasCleanupFault == true) return@synchronized false
        if (current.record == null) return@synchronized false
        current.revoked = true
        true
    }

    fun release(admission: CameraAdmission): Boolean =
        synchronized(lock) {
            val current = entry
            if (current == null || current.admission != admission && current.consumer != admission ||
                current.record == null && admission.generation != generation) {
                return@synchronized false
            }
            if (current.record == null && admission.purpose != CameraPurpose.UNIFIED) entry = null
            true
        }

    fun freezeUnified(admission: CameraAdmission): Boolean {
        val freeze = synchronized(lock) {
            entry?.takeIf { it.admission == admission && admission.generation == generation &&
                admission.purpose == CameraPurpose.UNIFIED && !it.stopping }?.freeze
        } ?: return false
        return runCatching { freeze() }.getOrDefault(false)
    }

    fun stopUnified(handle: String, completion: (Result<UnifiedCaptureStop>) -> Unit) {
        var immediate: Result<UnifiedCaptureStop>? = null
        val current = synchronized(lock) {
            if (scanHandle != handle || purpose != CameraPurpose.UNIFIED) {
                immediate = Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
                null
            } else {
                val current = entry
                when {
                    current == null -> { immediate = Result.success(UnifiedCaptureStop(handle, null, CameraStopEvidence.NEVER_STARTED)); null }
                    current.stopped != null -> { immediate = current.stopped; null }
                    else -> {
                        current.stopWaiters.add(completion)
                        if (current.stopping) null else { current.stopping = true; current }
                    }
                }
            }
        }
        immediate?.let { completion(it); return }
        if (current == null) return
        fun done(result: Result<CameraStopEvidence>) {
            val callbacks: List<(Result<UnifiedCaptureStop>) -> Unit>
            val observed = result.map { UnifiedCaptureStop(handle, current.admission, it) }
            synchronized(lock) {
                if (current.stopped != null) return
                current.stopped = observed
                callbacks = current.stopWaiters.toList()
                current.stopWaiters.clear()
            }
            callbacks.forEach { it(observed) }
        }
        val stop = current.stop
        if (stop != null) try { stop(::done) } catch (_: Exception) { done(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
        else if (current.close == null) done(Result.success(CameraStopEvidence.NEVER_STARTED))
        else done(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
    }

    fun retireUnifiedStop(receipt: UnifiedCaptureStop): Boolean = synchronized(lock) {
        if (entry?.record?.let { !it.presentationReleased } == true) return@synchronized false
        if (scanHandle == null && entry == null) return@synchronized true
        if (scanHandle != receipt.handle || purpose != CameraPurpose.UNIFIED) return@synchronized false
        val observed = receipt.admission
        if (observed != null && (entry?.admission != observed || observed.generation != generation)) return@synchronized false
        if (observed == null && entry != null) return@synchronized false
        entry = null; scanHandle = null
        true
    }

    fun clearHandle(handle: String): (() -> Unit)? =
        synchronized(lock) {
            if (scanHandle != handle) return@synchronized null
            entry?.takeIf { it.record != null }?.let {
                it.revoked = true
                return@synchronized it.close
            }
            scanHandle = null
            val current = entry
            entry = null
            current?.close
        }

    fun invalidate(): (() -> Unit)? =
        synchronized(lock) {
            if (generation < Long.MAX_VALUE) generation++
            entry?.takeIf { it.record != null }?.let {
                it.revoked = true
                return@synchronized it.close
            }
            scanHandle = null
            val current = entry
            entry = null
            current?.close
        }
}
